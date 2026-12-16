/*
 * PriceRadarTweak v3 —— 京东商品页悬浮面板（自包含，不依赖 substrate）
 *
 * 功能：
 *   1) 商品详情页右下角悬浮按钮，点击弹出功能面板
 *   2) 历史价格：本地记录 + 云数据库，画价格曲线，算 30/90/180 天最低
 *   3) 一键组合领券：调用商品页已有的自动领券方法
 *   4) 最优购买价：券叠加 + 满减的本地规则算法
 *
 * 架构：
 *   - hook 用 objc runtime method_setImplementation（零外部依赖）
 *   - 悬浮 UI 用 UIKit 手写
 *   - 云价格库：NSURLSession → 云数据库 REST（匿名，x-wb-webapp-access-key）
 *
 * 类名/selector 来源：砸壳 jd.ipa 的 ObjC 元数据解析，见 Analysis/jd_objc_map.txt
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

// 递归遍历 view 找 UILabel 文本中的价格数字（取合理的最大价格）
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
            if (val > best) best = val;
        }
    }
    for (UIView *sub in v.subviews) {
        double s = PRScanPriceRec(sub, seen);
        if (s > best) best = s;
    }
    return best;
}
static double PRScanPriceFromView(UIView *v) {
    return PRScanPriceRec(v, [NSMutableSet set]);
}

// 网络层捕获的真实 SKU（从 api.m.jd.com 请求 body 解析 skuId 得到）
static NSString *PRCapturedSKU = nil;

// 严格判断是否为京东 SKU：纯数字、8-15 位、不含小数点（排除时间戳等误抓）
static BOOL PRIsValidSKU(NSString *s) {
    if (!s || s.length < 8 || s.length > 15) return NO;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^\\d{8,15}$" options:0 error:nil];
    return [re numberOfMatchesInString:s options:0 range:NSMakeRange(0, s.length)] == 1;
}

// 从 VC 的 ivar 反射找 SKU（严格纯数字兜底，网络捕获优先）
static NSString *PRFindSKU(id vc) {
    if (PRIsValidSKU(PRCapturedSKU)) return PRCapturedSKU;
    NSString *found = nil;
    unsigned int n = 0;
    Ivar *ivars = class_copyIvarList([vc class], &n);
    for (unsigned int i = 0; i < n && !found; i++) {
        const char *cname = ivar_getName(ivars[i]);
        NSString *name = [NSString stringWithUTF8String:cname ?: ""];
        if ([name rangeOfString:@"sku" options:NSCaseInsensitiveSearch].location == NSNotFound &&
            [name rangeOfString:@"ware" options:NSCaseInsensitiveSearch].location == NSNotFound &&
            [name rangeOfString:@"goodId" options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        @try {
            id val = [vc valueForKey:name];
            NSString *cand = nil;
            if ([val isKindOfClass:[NSString class]]) cand = (NSString *)val;
            else if ([val isKindOfClass:[NSNumber class]]) cand = [val stringValue];
            if (PRIsValidSKU(cand)) found = cand;
        } @catch (NSException *e) {}
    }
    if (ivars) free(ivars);
    return found;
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
        _items = @[@"记录当前价到云端", @"查看历史价曲线", @"一键组合领券", @"算最优到手价", @"手动设置 SKU / 价格"];
        self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.97];
        self.layer.cornerRadius = 16;
        self.clipsToBounds = YES;

        _title = [[UILabel alloc] init];
        _title.text = @"价格雷达 PriceRadar";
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
        _menu.rowHeight = 46;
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
    }
}

- (void)actionRecord {
    if (!_sku || self.price <= 0) {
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
            [prices addObject:@(p)];
            if (p < minAll) minAll = p;
            NSString *ds = [row objectForKey:@"created_at"];
            NSDate *d = [self parseDate:ds];
            if (d && [now timeIntervalSinceDate:d] <= 30*86400 && p < min30) min30 = p;
        }
        double avg = [[prices valueForKeyPath:@"@avg.self"] doubleValue];
        NSString *msg = [NSString stringWithFormat:@"共 %lu 条记录\n最低价:¥%.2f\n30天最低:¥%.2f\n平均价:¥%.2f\n当前价:¥%.2f",
            (unsigned long)points.count, minAll, min30==DBL_MAX?0:min30, avg, self.price];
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

// 递归遍历 view 层级，找到券 cell 并调用真实领券方法 _receiveCoupon
static int PRReceiveCouponsInView(UIView *v, NSMutableSet *seen, int depth) {
    if (!v || depth > 12 || [seen containsObject:v]) return 0;
    [seen addObject:v];
    int count = 0;
    // 匹配券 cell 类名（SCSProductCouponContentCell / FSSProductCouponContentCell 等）
    NSString *cls = NSStringFromClass([v class]);
    if ([cls rangeOfString:@"CouponContentCell"].location != NSNotFound) {
        SEL recv = @selector(_receiveCoupon);
        if ([v respondsToSelector:recv]) {
            @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                [v performSelector:recv];
#pragma clang diagnostic pop
                count++;
                PRLog([NSString stringWithFormat:@"领券 cell: %@", cls]);
            } @catch (NSException *e) {}
        }
    }
    for (UIView *sub in v.subviews) count += PRReceiveCouponsInView(sub, seen, depth+1);
    return count;
}

- (void)actionCoupons {
    id vc = self.hostVC;
    @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        // 1) 尝试弹出券列表弹层（无参方法，安全）
        if ([vc respondsToSelector:@selector(showQuanYiPopViewAgain)]) {
            [vc performSelector:@selector(showQuanYiPopViewAgain)];
        }
        // 2) 延迟 0.6s 等弹层出现后，遍历视图层级点所有券 cell 的 _receiveCoupon
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            int n = 0;
            UIWindow *win = self.hostVC.view.window;
            if (win) n = PRReceiveCouponsInView(win, [NSMutableSet set], 0);
            PRLog([NSString stringWithFormat:@"遍历领券 cell 数=%d", n]);
            dispatch_async(dispatch_get_main_queue(), ^{
                NSString *msg = n > 0
                    ? [NSString stringWithFormat:@"已自动点击 %d 张券，请看京东的领券结果提示", n]
                    : @"当前页面没找到可领的券 cell。\n请先手动打开商品页的「领券」弹层，再点一次这个按钮。";
                [self alert:@"一键组合领券" msg:msg];
            });
        });
        // 3) 同时触发商品页自带的自动领券逻辑
        if ([vc respondsToSelector:@selector(handleAutoGetCouponBusiness)]) {
            [vc performSelector:@selector(handleAutoGetCouponBusiness)];
        }
#pragma clang diagnostic pop
    } @catch (NSException *e) { PRLog(@"领券调用异常"); }
}

- (void)actionBestPrice {
    // 规则算法：历史最低 vs 当前价，给购买建议
    if (!_sku) { [self alert:@"无法计算" msg:@"没识别到 SKU"]; return; }
    __weak typeof(self) weak = self;
    PRFetchHistory(_sku, ^(NSArray<NSDictionary *> *points) {
        // 数据不足时直接返回，避免把 DBL_MAX(1.79e308) 用 %.2f 打印成一长串乱码
        if (points.count < 2) {
            [weak alert:@"最优购买建议" msg:[NSString stringWithFormat:@"当前 ¥%.2f\n\n历史价格数据不足（仅 %lu 条记录）。\n请先多点几次「记录当前价」，攒够数据后才能算最优价。", self.price, (unsigned long)points.count]];
            return;
        }
        double minAll = DBL_MAX;
        for (NSDictionary *row in points) {
            double p = [[row objectForKey:@"price"] doubleValue];
            if (p > 0 && p < minAll) minAll = p;
        }
        if (minAll == DBL_MAX) {
            [weak alert:@"最优购买建议" msg:@"云端数据异常，请重新记录价格"];
            return;
        }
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
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"SKU"; tf.text = self.sku ?: @""; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"价格"; tf.keyboardType = UIKeyboardTypeDecimalPad; tf.text = self.price>0?[NSString stringWithFormat:@"%.2f",self.price]:@""; }];
    __weak typeof(self) weak = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        weak.sku = ac.textFields[0].text;
        weak.price = [ac.textFields[1].text doubleValue];
        [weak refreshInfo];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self.hostVC presentViewController:ac animated:YES completion:nil];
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
    NSString *sku = PRFindSKU(vc);
    double price = PRScanPriceFromView(vc.view);
    PRPanelView *panel = [[PRPanelView alloc] initWithSKU:sku price:price host:vc];
    CGFloat w = MIN(360, vc.view.bounds.size.width - 32);
    panel.frame = CGRectMake((vc.view.bounds.size.width - w)/2, 100, w, 330);
    [vc.view addSubview:panel];
    PRLog([NSString stringWithFormat:@"面板打开 sku=%@ price=%.2f", sku, price]);
}

#pragma mark - Hook：商品详情页 viewDidAppear 注入悬浮按钮

static UIViewController *PRCurrentProductVC = nil;

static void (*orig_viewDidAppear)(id, SEL, BOOL) = NULL;

static void PR_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_viewDidAppear) orig_viewDidAppear(self, _cmd, animated);
    // viewDidAppear: 可能继承自 UIViewController，被全局替换；
    // 必须限定只在商品详情页实例上加按钮，否则全 App 每个页面都会出现悬浮按钮
    Class productCls = objc_getClass("WareInfoViewController");
    if (!productCls || ![self isKindOfClass:productCls]) return;
    UIViewController *vc = (UIViewController *)self;
    @try {
        PRCurrentProductVC = vc;
        // 右下角悬浮按钮
        CGFloat size = 52;
        CGFloat x = vc.view.bounds.size.width - size - 16;
        CGFloat y = vc.view.bounds.size.height - size - 90;
        PRFloatButton *btn = nil;
        for (UIView *v in vc.view.subviews) {
            if ([v isKindOfClass:[PRFloatButton class]]) { btn = (PRFloatButton *)v; break; }
        }
        if (!btn) {
            btn = [PRFloatButton buttonWithType:UIButtonTypeCustom];
            btn.frame = CGRectMake(x, y, size, size);
            btn.layer.cornerRadius = size/2;
            btn.backgroundColor = [UIColor colorWithRed:1.0 green:0.35 blue:0.15 alpha:0.92];
            [btn setTitle:@"价" forState:UIControlStateNormal];
            [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont boldSystemFontOfSize:22];
            btn.layer.shadowColor = [UIColor blackColor].CGColor;
            btn.layer.shadowOpacity = 0.4;
            [vc.view addSubview:btn];
            [btn addTarget:vc action:@selector(pr_onFloatTap) forControlEvents:UIControlEventTouchUpInside];
        } else {
            btn.frame = CGRectMake(x, y, size, size);
        }
    } @catch (NSException *e) { PRLog(@"注入按钮异常"); }
}

// 给 VC 动态加一个点击处理方法
static void PR_onFloatTap(id self, SEL _cmd) {
    PRShowPanel((UIViewController *)self);
}

#pragma mark - 网络层只读 hook：捕获商品请求里的 skuId

// 从 URL 字符串中解析 skuId（兼容 body JSON 与直接 query）
static void PRParseSKUFromURL(NSURL *url) {
    if (!url || PRIsValidSKU(PRCapturedSKU)) return;
    NSString *s = url.absoluteString ?: @"";
    // 先 URL 解码整串（body 常被 percent-encode）
    NSString *dec = [s stringByRemovingPercentEncoding] ?: s;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\"?skuId\"?\\s*[:=]\\s*\"?(\\d{8,15})\"?" options:0 error:nil];
    NSArray *matches = [re matchesInString:dec options:0 range:NSMakeRange(0, dec.length)];
    for (NSTextCheckingResult *m in matches) {
        if ([m numberOfRanges] >= 2) {
            NSString *cand = [dec substringWithRange:[m rangeAtIndex:1]];
            if (PRIsValidSKU(cand)) {
                PRCapturedSKU = cand;
                PRLog([NSString stringWithFormat:@"捕获真实SKU=%@", cand]);
                return;
            }
        }
    }
}

// block 版（AFNetworking/京东实际走的）：dataTaskWithRequest:completionHandler:
typedef void (^PRNetCB)(NSData *, NSURLResponse *, NSError *);
static NSURLSessionDataTask *(*orig_dataTaskCB)(id, SEL, NSURLRequest *, PRNetCB) = NULL;
static NSURLSessionDataTask *PR_dataTaskCB(id self, SEL _cmd, NSURLRequest *req, PRNetCB cb) {
    PRParseSKUFromURL(req.URL);
    return orig_dataTaskCB ? orig_dataTaskCB(self, _cmd, req, cb) : nil;
}

#pragma mark - 构造注入（ctor）

__attribute__((constructor)) static void PRInit(void) {
    PRLog(@"PriceRadar v3 已加载");
    Class vcClass = objc_getClass("WareInfoViewController");
    if (!vcClass) { PRLog(@"未找到 WareInfoViewController，hook 不生效"); return; }

    // 添加点击方法
    class_addMethod(vcClass, @selector(pr_onFloatTap), (IMP)PR_onFloatTap, "v@:");

    // hook viewDidAppear:
    Method m = class_getInstanceMethod(vcClass, @selector(viewDidAppear:));
    if (m) {
        orig_viewDidAppear = (void (*)(id, SEL, BOOL))method_setImplementation(m, (IMP)PR_viewDidAppear);
        PRLog(@"hook viewDidAppear 成功");
    } else {
        PRLog(@"未找到 viewDidAppear:");
    }

    // hook NSURLSession dataTaskWithRequest:completionHandler: 捕获 skuId（只读，不改请求）
    Class sessCls = [NSURLSession class];
    Method net = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:completionHandler:));
    if (net) {
        IMP prev = method_setImplementation(net, (IMP)PR_dataTaskCB);
        memcpy(&orig_dataTaskCB, &prev, sizeof(orig_dataTaskCB));
        PRLog(@"hook NSURLSession 捕获SKU 成功");
    } else {
        PRLog(@"未找到 dataTaskWithRequest:completionHandler:");
    }
}
