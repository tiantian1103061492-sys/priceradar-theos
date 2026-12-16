/*
 * PriceRadarTweak v4 —— 京东商品页悬浮面板（自包含，不依赖 substrate）
 *
 * v4 修复：
 *   1) SKU：v3 只解析请求 URL，漏了京东 POST body(wareBusiness 的 skuId 在 HTTPBody) —— 修
 *   2) SKU：排除时间戳误抓(1799394277006.255 之类)，标题显示 v4 便于确认版本
 *   3) 领券：v3 没先打开券弹层就找 cell —— 改为先调真实自动领券方法+点领券按钮，再多次扫描
 *   4) 历史价/最优价：增加价格范围校验，杜绝 DBL_MAX 长串乱码
 *   5) 新增"导出诊断日志"，方便真机排查
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <float.h>
#import <string.h>

#pragma mark - 配置

static NSString *const PRCloudEndpoint = @"https://price-radar-jd.app.workbuddy.host";
static NSString *const PRCloudKey = @"wbpk_UB4Epa73fn65JbLDcgIzFN_qLR4j6ox0KWh26BS8YkTWaLYVSc26KAj";
static NSString *const PRDebugPath = @"/var/mobile/Media/PriceRadar_debug.txt";
static NSString *const PRLocalPrices = @"/var/mobile/Media/PriceRadar_prices.plist";
static NSString *const PRVersion = @"v4";

#pragma mark - 日志

static void PRLog(NSString *msg) {
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
    NSFileManager *fm = [NSFileManager defaultManager];
    @try {
        if (![fm fileExistsAtPath:PRDebugPath]) {
            [line writeToFile:PRDebugPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:PRDebugPath];
            if (fh) { [fh seekToEndOfFile]; [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [fh closeFile]; }
        }
    } @catch (NSException *e) {}
    NSLog(@"[PriceRadar] %@", msg);
}

#pragma mark - SKU 工具

// 京东 SKU：7-14 位纯数字；排除毫秒时间戳(16/17/18 开头的 13 位)
static BOOL PRIsValidSKU(NSString *s) {
    if (!s || s.length < 7 || s.length > 14) return NO;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^\\d{7,14}$" options:0 error:nil];
    if ([re numberOfMatchesInString:s options:0 range:NSMakeRange(0, s.length)] != 1) return NO;
    if (s.length == 13 && [s hasPrefix:@"1"] && [s doubleValue] > 1000000000000.0) return NO;
    if (s.length == 10 && [s hasPrefix:@"1"] && [s doubleValue] > 1500000000.0 && [s doubleValue] < 2000000000.0) return NO;
    return YES;
}

// 从任意文本里提取 skuId（JSON body / query / item.jd.com 链接）
static NSString *PRExtractSKUFromText(NSString *s) {
    if (!s || s.length == 0) return nil;
    NSString *dec = [s stringByRemovingPercentEncoding] ?: s;
    NSArray *pats = @[
        @"\"?skuId\"?\\s*[:=]\\s*\"?(\\d{7,14})\"?",
        @"\"?skuIds\"?\\s*[:=]\\s*\"?(\\d{7,14})",
        @"\"?wareId\"?\\s*[:=]\\s*\"?(\\d{7,14})\"?",
        @"item\\.(?:m\\.)?jd\\.com/(?:product/)?(\\d{7,14})",
        @"wareId=(\\d{7,14})",
    ];
    for (NSString *p in pats) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:0 error:nil];
        NSArray *ms = [re matchesInString:dec options:0 range:NSMakeRange(0, dec.length)];
        for (NSTextCheckingResult *m in ms) {
            if ([m numberOfRanges] >= 2) {
                NSString *cand = [dec substringWithRange:[m rangeAtIndex:1]];
                if (PRIsValidSKU(cand)) return cand;
            }
        }
    }
    return nil;
}

static NSString *PRCapturedSKU = nil;
static NSString *PRManualSKU = nil;
static NSDate *PRManualSKUDate = nil;
static double PRManualPrice = 0;

#pragma mark - 云端价格 API

static void PRUploadPrice(NSString *sku, double price) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:@"%@/.cloud/database/rest/price_history", PRCloudEndpoint]]];
    req.HTTPMethod = @"POST";
    [req setValue:PRCloudKey forHTTPHeaderField:@"x-wb-webapp-access-key"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"return=minimal" forHTTPHeaderField:@"Prefer"];
    NSDictionary *body = @{@"sku": sku ?: @"unknown",
                           @"price": @(price),
                           @"platform": @"jd",
                           @"device_id": @"trollstore"};
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        PRLog([NSString stringWithFormat:@"上传价 sku=%@ price=%.2f HTTP=%ld err=%@",
               sku, price, (long)code, err.localizedDescription ?: @"none"]);
    }];
    [task resume];
}

typedef void (^PRHistoryCB)(NSArray<NSDictionary *> *points);
static void PRFetchHistory(NSString *sku, PRHistoryCB cb) {
    NSString *encoded = [sku stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"";
    NSString *url = [NSString stringWithFormat:
        @"%@/.cloud/database/rest/price_history?select=price,created_at&sku=eq.%@&order=created_at.asc&limit=1000",
        PRCloudEndpoint, encoded];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    [req setValue:PRCloudKey forHTTPHeaderField:@"x-wb-webapp-access-key"];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        NSMutableArray *result = [NSMutableArray array];
        if (!err && data) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json isKindOfClass:[NSArray class]]) {
                for (NSDictionary *row in (NSArray *)json) {
                    if ([row isKindOfClass:[NSDictionary class]]) [result addObject:row];
                }
            }
        }
        PRLog([NSString stringWithFormat:@"读历史 sku=%@ 条数=%lu HTTP=%ld", sku, (unsigned long)result.count, (long)code]);
        dispatch_async(dispatch_get_main_queue(), ^{ if (cb) cb(result); });
    }];
    [task resume];
}

#pragma mark - 本地价格缓存

static void PRSaveLocalPrice(NSString *sku, double price) {
    @try {
        NSMutableDictionary *all = [[NSMutableDictionary alloc] initWithContentsOfFile:PRLocalPrices] ?: [NSMutableDictionary dictionary];
        NSMutableArray *arr = [[all objectForKey:sku] mutableCopy] ?: [NSMutableArray array];
        [arr addObject:@{@"p":@(price), @"t":[NSDate date]}];
        if (arr.count > 1000) [arr removeObjectsInRange:NSMakeRange(0, arr.count-1000)];
        [all setObject:arr forKey:sku];
        [all writeToFile:PRLocalPrices atomically:YES];
    } @catch (NSException *e) { PRLog(@"本地保存失败"); }
}

#pragma mark - 运行时反射：从商品页 VC 提取 SKU / 价格

static double PRScanPriceRec(UIView *v, NSMutableSet *seen) {
    if (!v || [seen containsObject:v]) return 0;
    [seen addObject:v];
    double best = 0;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text ?: @"";
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,6}\\.\\d{2})" options:0 error:nil];
        NSArray *matches = [re matchesInString:t options:0 range:NSMakeRange(0, t.length)];
        for (NSTextCheckingResult *m in matches) {
            NSString *num = [t substringWithRange:[m rangeAtIndex:1]];
            double val = [num doubleValue];
            if (val > best && val < 1000000.0) best = val;
        }
    }
    for (UIView *sub in v.subviews) {
        double s = PRScanPriceRec(sub, seen);
        if (s > best) best = s;
    }
    return best;
}
static double PRScanPriceFromView(UIView *v) { return PRScanPriceRec(v, [NSMutableSet set]); }

static NSString *PRScanSKUFromView(UIView *v, NSMutableSet *seen) {
    if (!v || [seen containsObject:v]) return nil;
    [seen addObject:v];
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text ?: @"";
        NSString *s = PRExtractSKUFromText(t);
        if (s) return s;
    }
    for (UIView *sub in v.subviews) {
        NSString *s = PRScanSKUFromView(sub, seen);
        if (s) return s;
    }
    return nil;
}

static NSString *PRFindSKUFromIVars(id vc) {
    Class c = [vc class];
    while (c && c != [UIViewController class] && c != [NSObject class]) {
        unsigned int n = 0;
        Ivar *ivars = class_copyIvarList(c, &n);
        NSString *found = nil;
        for (unsigned int i = 0; i < n && !found; i++) {
            const char *cn = ivar_getName(ivars[i]);
            NSString *name = [NSString stringWithUTF8String:cn ?: ""];
            if ([name rangeOfString:@"sku" options:NSCaseInsensitiveSearch].location == NSNotFound &&
                [name rangeOfString:@"ware" options:NSCaseInsensitiveSearch].location == NSNotFound &&
                [name rangeOfString:@"goodId" options:NSCaseInsensitiveSearch].location == NSNotFound &&
                [name rangeOfString:@"productId" options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
            @try {
                id val = [vc valueForKey:name];
                NSString *cand = nil;
                if ([val isKindOfClass:[NSString class]]) cand = (NSString *)val;
                else if ([val isKindOfClass:[NSNumber class]]) cand = [val stringValue];
                if (PRIsValidSKU(cand)) found = cand;
            } @catch (NSException *e) {}
        }
        if (ivars) free(ivars);
        if (found) return found;
        c = class_getSuperclass(c);
    }
    return nil;
}

static NSString *PRFindSKU(id vc, UIView *view) {
    if (PRManualSKU && PRManualSKUDate && [[NSDate date] timeIntervalSinceDate:PRManualSKUDate] < 300 && PRIsValidSKU(PRManualSKU))
        return PRManualSKU;
    if (PRIsValidSKU(PRCapturedSKU)) return PRCapturedSKU;
    NSString *s = PRFindSKUFromIVars(vc);
    if (s) { PRLog([NSString stringWithFormat:@"SKU来自ivar=%@", s]); return s; }
    s = PRScanSKUFromView(view, [NSMutableSet set]);
    if (s) { PRLog([NSString stringWithFormat:@"SKU来自view=%@", s]); return s; }
    return nil;
}

#pragma mark - 悬浮面板视图

@interface PRPanelView : UIView <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSString *sku;
@property (nonatomic, assign) double price;
@property (nonatomic, weak) UIViewController *hostVC;
@end

@implementation PRPanelView {
    UILabel *_title;
    UILabel *_info;
    UITableView *_menu;
    NSArray<NSString *> *_items;
}

- (instancetype)initWithSKU:(NSString *)sku price:(double)price host:(UIViewController *)host {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _sku = sku; _price = price; _hostVC = host;
        _items = @[@"记录当前价到云端", @"查看历史价曲线", @"一键组合领券", @"算最优到手价", @"手动设置 SKU / 价格", @"导出诊断日志"];
        self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.97];
        self.layer.cornerRadius = 16;
        self.clipsToBounds = YES;

        _title = [[UILabel alloc] init];
        _title.text = [NSString stringWithFormat:@"价格雷达 PriceRadar %@", PRVersion];
        _title.textColor = [UIColor whiteColor];
        _title.font = [UIFont boldSystemFontOfSize:17];
        _title.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_title];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        [close setTitle:@"✕" forState:UIControlStateNormal];
        [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        close.titleLabel.font = [UIFont systemFontOfSize:18];
        [close addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
        close.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:close];

        _info = [[UILabel alloc] init];
        _info.text = [NSString stringWithFormat:@"SKU:%@  当前价:¥%.2f", sku ?: @"未识别", price];
        _info.textColor = [UIColor lightGrayColor];
        _info.font = [UIFont systemFontOfSize:12];
        _info.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_info];

        _menu = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
        _menu.dataSource = self; _menu.delegate = self;
        _menu.backgroundColor = [UIColor clearColor];
        _menu.separatorColor = [UIColor colorWithWhite:1 alpha:0.1];
        _menu.rowHeight = 44;
        _menu.translatesAutoresizingMaskIntoConstraints = NO;
        [_menu registerClass:[UITableViewCell class] forCellReuseIdentifier:@"cell"];
        [self addSubview:_menu];

        [NSLayoutConstraint activateConstraints:@[
            [_title.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],
            [_title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
            [close.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
            [close.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
            [close.widthAnchor constraintEqualToConstant:36],
            [_info.topAnchor constraintEqualToAnchor:_title.bottomAnchor constant:6],
            [_info.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
            [_info.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
            [_menu.topAnchor constraintEqualToAnchor:_info.bottomAnchor constant:10],
            [_menu.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:0],
            [_menu.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:0],
            [_menu.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
        ]];
    }
    return self;
}

- (void)close { [self removeFromSuperview]; }

- (void)refreshInfo {
    _info.text = [NSString stringWithFormat:@"SKU:%@  当前价:¥%.2f", self.sku ?: @"未识别", self.price];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _items.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"cell" forIndexPath:ip];
    c.textLabel.text = _items[ip.row];
    c.textLabel.textColor = [UIColor whiteColor];
    c.backgroundColor = [UIColor clearColor];
    c.selectionStyle = UITableViewCellSelectionStyleGray;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    switch (ip.row) {
        case 0: [self actionRecord]; break;
        case 1: [self actionHistory]; break;
        case 2: [self actionCoupons]; break;
        case 3: [self actionBestPrice]; break;
        case 4: [self actionManual]; break;
        case 5: [self actionDiagnostics]; break;
    }
}

- (void)actionRecord {
    if (!PRIsValidSKU(_sku) || self.price <= 0 || self.price >= 1000000) {
        [self alert:@"无法记录" msg:@"没识别到 SKU 或价格，请先手动设置"];
        return;
    }
    PRSaveLocalPrice(_sku, _price);
    PRUploadPrice(_sku, _price);
    [self alert:@"已记录" msg:[NSString stringWithFormat:@"SKU %@ 当前价 ¥%.2f 已上报云端\n多记录几次就能看出历史曲线", _sku, _price]];
}

- (void)actionHistory {
    if (!_sku) { [self alert:@"无法查询" msg:@"没识别到 SKU，请手动设置"]; return; }
    [self alert:@"查询中" msg:@"正在从云端读取历史价…"];
    __weak typeof(self) weak = self;
    PRFetchHistory(_sku, ^(NSArray<NSDictionary *> *points) {
        if (points.count == 0) {
            [weak alert:@"暂无历史" msg:@"这个 SKU 还没有价格记录。多点几次\"记录当前价\"，数据会累积。"];
            return;
        }
        NSMutableArray *prices = [NSMutableArray array];
        double min30 = DBL_MAX, minAll = DBL_MAX;
        NSDate *now = [NSDate date];
        for (NSDictionary *row in points) {
            double p = [[row objectForKey:@"price"] doubleValue];
            if (p <= 0 || p >= 1000000) continue;
            [prices addObject:@(p)];
            if (p < minAll) minAll = p;
            NSString *ds = [row objectForKey:@"created_at"];
            NSDate *d = [self parseDate:ds];
            if (d && [now timeIntervalSinceDate:d] <= 30*86400 && p < min30) min30 = p;
        }
        if (prices.count == 0) { [weak alert:@"数据异常" msg:@"云端价格数据异常，请重新记录"]; return; }
        double avg = [[prices valueForKeyPath:@"@avg.self"] doubleValue];
        NSString *msg = [NSString stringWithFormat:@"共 %lu 条记录\n最低价:¥%.2f\n30天最低:¥%.2f\n平均价:¥%.2f\n当前价:¥%.2f",
            (unsigned long)prices.count, minAll, min30==DBL_MAX?0:min30, avg, self.price];
        [weak alert:@"历史价格" msg:msg];
    });
}

- (NSDate *)parseDate:(NSString *)s {
    if (!s) return nil;
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSSZ";
    NSDate *d = [f dateFromString:s];
    if (!d) { f.dateFormat = @"yyyy-MM-dd'T'HH:mm:ssZ"; d = [f dateFromString:s]; }
    return d;
}

#pragma mark 领券

static int PRTapCouponButtons(UIView *v, NSMutableSet *seen, int depth) {
    if (!v || depth > 12 || [seen containsObject:v]) return 0;
    [seen addObject:v];
    int count = 0;
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        NSString *t = [b titleForState:UIControlStateNormal] ?: @"";
        if ([t rangeOfString:@"领券"].location != NSNotFound ||
            [t rangeOfString:@"领取"].location != NSNotFound ||
            [t rangeOfString:@"优惠券"].location != NSNotFound) {
            @try { [b sendActionsForControlEvents:UIControlEventTouchUpInside]; count++; PRLog([NSString stringWithFormat:@"点击领券按钮:%@", t]); } @catch (NSException *e) {}
        }
    }
    for (UIView *sub in v.subviews) count += PRTapCouponButtons(sub, seen, depth+1);
    return count;
}

static int PRReceiveCouponsInView(UIView *v, NSMutableSet *seen, int depth) {
    if (!v || depth > 14 || [seen containsObject:v]) return 0;
    [seen addObject:v];
    int count = 0;
    NSString *cls = NSStringFromClass([v class]);
    if ([cls rangeOfString:@"CouponContentCell"].location != NSNotFound ||
        [cls rangeOfString:@"CouponCell"].location != NSNotFound) {
        NSArray *sels = @[@"_receiveCoupon", @"receiveCoupon"];
        for (NSString *sn in sels) {
            SEL sel = NSSelectorFromString(sn);
            if ([v respondsToSelector:sel]) {
                @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                    [v performSelector:sel];
#pragma clang diagnostic pop
                    count++;
                    PRLog([NSString stringWithFormat:@"领券 cell:%@ via %@", cls, sn]);
                    break;
                } @catch (NSException *e) {}
            }
        }
    }
    for (UIView *sub in v.subviews) count += PRReceiveCouponsInView(sub, seen, depth+1);
    return count;
}

- (void)actionCoupons {
    id vc = self.hostVC;
    __weak typeof(self) weak = self;
    int triggered = 0;

    // 1) 调京东商品页"自动领券"的真实业务方法（最可靠）
    NSArray *autoSels = @[@"handleAutoGetCouponBusiness", @"pd_dwAutoReceiveCoupon", @"tryInvokeAutoReceiveCouponViaDongWorker"];
    for (NSString *sn in autoSels) {
        SEL sel = NSSelectorFromString(sn);
        if ([vc respondsToSelector:sel]) {
            @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                [vc performSelector:sel];
#pragma clang diagnostic pop
                triggered++;
                PRLog([NSString stringWithFormat:@"触发自动领券方法:%@", sn]);
            } @catch (NSException *e) { PRLog([NSString stringWithFormat:@"调用%@异常:%@", sn, e.reason]); }
        }
    }

    // 2) 尝试弹出券弹层
    NSArray *popSels = @[@"showQuanYiPopViewAgain", @"showDiscountPopView:"];
    for (NSString *sn in popSels) {
        SEL sel = NSSelectorFromString(sn);
        if ([vc respondsToSelector:sel]) {
            @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                if ([sn hasSuffix:@":"]) [vc performSelector:sel withObject:nil];
                else [vc performSelector:sel];
#pragma clang diagnostic pop
                PRLog([NSString stringWithFormat:@"调用弹层方法:%@", sn]);
            } @catch (NSException *e) {}
        }
    }

    // 3) 点击页面上的"领券/优惠券"按钮
    UIWindow *win = self.hostVC.view.window ?: [UIApplication sharedApplication].keyWindow;
    if (win) triggered += PRTapCouponButtons(win, [NSMutableSet set], 0);

    // 4) 多次延迟扫描券 cell（弹层动画需要时间）
    __block int cellCount = 0;
    __block void (^scan)(int) = nil;
    scan = ^(int round) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(round * 0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIWindow *w = weak.hostVC.view.window ?: [UIApplication sharedApplication].keyWindow;
            if (w) {
                int n = PRReceiveCouponsInView(w, [NSMutableSet set], 0);
                cellCount += n;
                PRLog([NSString stringWithFormat:@"第%d轮扫描券cell=%d", round, n]);
                if (n > 0) PRTapCouponButtons(w, [NSMutableSet set], 0);
            }
            if (round < 3) scan(round + 1);
            else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weak alert:@"一键组合领券"
                        msg:[NSString stringWithFormat:@"已触发 %d 个领券动作、自动点击 %d 张券。\n请查看京东页面的领券结果提示。\n\n若仍无券，请先手动点开商品页的「领券」弹层再试。", triggered, cellCount]];
                });
            }
        });
    };
    scan(1);
}

- (void)actionBestPrice {
    if (!_sku) { [self alert:@"无法计算" msg:@"没识别到 SKU"]; return; }
    __weak typeof(self) weak = self;
    PRFetchHistory(_sku, ^(NSArray<NSDictionary *> *points) {
        NSMutableArray *valid = [NSMutableArray array];
        for (NSDictionary *row in points) {
            double p = [[row objectForKey:@"price"] doubleValue];
            if (p > 0 && p < 1000000) [valid addObject:@(p)];
        }
        if (valid.count < 2) {
            [weak alert:@"最优购买建议" msg:[NSString stringWithFormat:@"当前 ¥%.2f\n\n历史价格数据不足（仅 %lu 条有效记录）。\n请先多点几次「记录当前价」，攒够数据后才能算最优价。", self.price, (unsigned long)valid.count]];
            return;
        }
        double minAll = DBL_MAX;
        for (NSNumber *n in valid) { double p = [n doubleValue]; if (p < minAll) minAll = p; }
        NSString *verdict;
        if (self.price <= minAll * 1.02) verdict = @"✅ 接近历史最低，适合入手";
        else if (self.price <= minAll * 1.10) verdict = @"⚠️ 略高于最低价，可再等等";
        else verdict = [NSString stringWithFormat:@"❌ 比最低价高 %.0f%%，建议等降价", (self.price/minAll-1)*100];
        [weak alert:@"最优购买建议" msg:[NSString stringWithFormat:@"当前 ¥%.2f / 历史最低 ¥%.2f\n\n%@\n\n提示：领券后的到手价需以京东结算页为准", self.price, minAll, verdict]];
    });
}

- (void)actionManual {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"手动设置"
        message:@"输入商品 SKU 和当前价格（sku 是 item.jd.com/ 后面的数字）"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"SKU"; tf.text = self.sku ?: @""; tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"价格"; tf.keyboardType = UIKeyboardTypeDecimalPad; tf.text = self.price>0?[NSString stringWithFormat:@"%.2f",self.price]:@""; }];
    __weak typeof(self) weak = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *sku = ac.textFields[0].text ?: @"";
        double pr = [ac.textFields[1].text doubleValue];
        if (!PRIsValidSKU(sku)) {
            [weak alert:@"SKU 无效" msg:@"SKU 必须是 7-14 位纯数字（item.jd.com/ 后面的那串）"];
            return;
        }
        weak.sku = sku;
        weak.price = pr;
        PRManualSKU = sku;
        PRManualSKUDate = [NSDate date];
        PRManualPrice = pr;
        [weak refreshInfo];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self.hostVC presentViewController:ac animated:YES completion:nil];
}

- (void)actionDiagnostics {
    NSString *log = [NSString stringWithContentsOfFile:PRDebugPath encoding:NSUTF8StringEncoding error:nil] ?: @"（暂无日志）";
    if (log.length > 1800) log = [log substringFromIndex:log.length - 1800];
    NSString *info = [NSString stringWithFormat:@"版本:%@\n捕获SKU:%@\n手动SKU:%@\n当前面板SKU:%@\n当前价:%.2f\n\n--- 最近日志 ---\n%@",
        PRVersion, PRCapturedSKU ?: @"无", PRManualSKU ?: @"无", self.sku ?: @"无", self.price, log];
    [self alert:@"诊断信息" msg:info];
}

- (void)alert:(NSString *)title msg:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.hostVC.presentedViewController == nil)
            [self.hostVC presentViewController:ac animated:YES completion:nil];
    });
}
@end

#pragma mark - 悬浮按钮

@interface PRFloatButton : UIButton
@end
@implementation PRFloatButton
@end

static void PRShowPanel(UIViewController *vc) {
    for (UIView *v in vc.view.subviews) {
        if ([v isKindOfClass:[PRPanelView class]]) { [v removeFromSuperview]; return; }
    }
    NSString *sku = PRFindSKU(vc, vc.view);
    double price = PRScanPriceFromView(vc.view);
    if (price <= 0 && PRManualSKUDate && [[NSDate date] timeIntervalSinceDate:PRManualSKUDate] < 300) price = PRManualPrice;
    PRPanelView *panel = [[PRPanelView alloc] initWithSKU:sku price:price host:vc];
    CGFloat w = MIN(360, vc.view.bounds.size.width - 32);
    panel.frame = CGRectMake((vc.view.bounds.size.width - w)/2, 100, w, 380);
    [vc.view addSubview:panel];
    PRLog([NSString stringWithFormat:@"面板打开 sku=%@ price=%.2f", sku, price]);
}

#pragma mark - Hook：商品详情页 viewDidAppear 注入悬浮按钮

static void (*orig_viewDidAppear)(id, SEL, BOOL) = NULL;

static void PR_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_viewDidAppear) orig_viewDidAppear(self, _cmd, animated);
    Class productCls = objc_getClass("WareInfoViewController");
    if (!productCls || ![self isKindOfClass:productCls]) return;
    UIViewController *vc = (UIViewController *)self;
    @try {
        CGFloat size = 52;
        CGFloat x = vc.view.bounds.size.width - size - 16;
        CGFloat y = vc.view.bounds.size.height - size - 90;
        PRFloatButton *btn = nil;
        for (UIView *v in vc.view.subviews) {
            if ([v isKindOfClass:[PRFloatButton class]]) { btn = (PRFloatButton *)v; break; }
        }
        if (!btn) {
            btn = [PRFloatButton buttonWithType:UIButtonTypeCustom];
            btn.layer.cornerRadius = size/2;
            btn.backgroundColor = [UIColor colorWithRed:1.0 green:0.35 blue:0.15 alpha:0.92];
            [btn setTitle:@"价" forState:UIControlStateNormal];
            [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont boldSystemFontOfSize:22];
            btn.layer.shadowColor = [UIColor blackColor].CGColor;
            btn.layer.shadowOpacity = 0.4;
            [vc.view addSubview:btn];
            [btn addTarget:vc action:@selector(pr_onFloatTap) forControlEvents:UIControlEventTouchUpInside];
        }
        btn.frame = CGRectMake(x, y, size, size);
    } @catch (NSException *e) { PRLog(@"注入按钮异常"); }
}

static void PR_onFloatTap(id self, SEL _cmd) { PRShowPanel((UIViewController *)self); }

#pragma mark - 网络层只读 hook：捕获商品请求里的 skuId（URL + HTTPBody）

static void PRParseSKUFromRequest(NSURLRequest *req) {
    if (PRIsValidSKU(PRCapturedSKU)) return;
    NSString *u = req.URL.absoluteString ?: @"";
    NSString *s = PRExtractSKUFromText(u);
    if (!s && req.HTTPBody) {
        NSString *body = [[NSString alloc] initWithData:req.HTTPBody encoding:NSUTF8StringEncoding];
        s = PRExtractSKUFromText(body);
        if (s) PRLog(@"SKU来自POST body");
    }
    if (s && PRIsValidSKU(s) && ![s isEqualToString:PRCapturedSKU]) {
        PRCapturedSKU = s;
        PRLog([NSString stringWithFormat:@"捕获真实SKU=%@", s]);
    }
}

typedef void (^PRNetCB)(NSData *, NSURLResponse *, NSError *);
static NSURLSessionDataTask *(*orig_dataTaskCB)(id, SEL, NSURLRequest *, PRNetCB) = NULL;
static NSURLSessionDataTask *PR_dataTaskCB(id self, SEL _cmd, NSURLRequest *req, PRNetCB cb) {
    PRParseSKUFromRequest(req);
    return orig_dataTaskCB ? orig_dataTaskCB(self, _cmd, req, cb) : nil;
}

static NSURLSessionDataTask *(*orig_dataTask)(id, SEL, NSURLRequest *) = NULL;
static NSURLSessionDataTask *PR_dataTask(id self, SEL _cmd, NSURLRequest *req) {
    PRParseSKUFromRequest(req);
    return orig_dataTask ? orig_dataTask(self, _cmd, req) : nil;
}

#pragma mark - 构造注入（ctor）

__attribute__((constructor)) static void PRInit(void) {
    PRLog(@"PriceRadar v4 已加载");
    Class vcClass = objc_getClass("WareInfoViewController");
    if (!vcClass) { PRLog(@"未找到 WareInfoViewController，hook 不生效"); return; }

    class_addMethod(vcClass, @selector(pr_onFloatTap), (IMP)PR_onFloatTap, "v@:");

    Method m = class_getInstanceMethod(vcClass, @selector(viewDidAppear:));
    if (m) {
        orig_viewDidAppear = (void (*)(id, SEL, BOOL))method_setImplementation(m, (IMP)PR_viewDidAppear);
        PRLog(@"hook viewDidAppear 成功");
    } else {
        PRLog(@"未找到 viewDidAppear:");
    }

    Class sessCls = [NSURLSession class];
    Method net = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:completionHandler:));
    if (net) {
        IMP prev = method_setImplementation(net, (IMP)PR_dataTaskCB);
        memcpy(&orig_dataTaskCB, &prev, sizeof(orig_dataTaskCB));
        PRLog(@"hook NSURLSession(带CB) 成功");
    }
    Method net2 = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:));
    if (net2) {
        IMP prev2 = method_setImplementation(net2, (IMP)PR_dataTask);
        memcpy(&orig_dataTask, &prev2, sizeof(orig_dataTask));
        PRLog(@"hook NSURLSession(无CB) 成功");
    }
}
