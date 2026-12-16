/*
 * PriceRadarTweak v8 —— 京东商品页悬浮面板（自包含，不依赖 substrate）
 *
 * v5 基于真机 syslog 证据修复（2026-12-16 抓包）：
 *  证据1: SKU 在 openApp.jdMobile://virtual?params=...%22skuId%22%3A%22100410832508%22 (跳转 scheme)
 *        -> hook UIApplication openURL + 深度遍历 VC model + POST body + 双重 URL 解码
 *  证据2: 券弹层是 pages.jd.com/app/couponPop 的 H5(WKWebView)，原生 cell 遍历永远=0
 *        -> hook WKWebView loadRequest 记录 URL，一键领券注入 JS 点击 H5"领取"按钮
 *  证据3: Sandbox deny file-write-create /var/mobile/Media/PriceRadar_debug.txt
 *        -> 日志改用内存环形缓冲，诊断面板直接显示，NSLog 保留供 syslog 抓取
 *  证据4: Presenting from detached WareInfoViewController is discouraged
 *        -> alert 改用 keyWindow 顶层 VC present
 *  新增: AI 组合领券分析 —— 调用云端免密钥大模型(.cloud/llm/chat/completions, SSE)
 *        传入当前价/历史最低/领到的券，模型返回组合领券与最优购买建议
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <float.h>
#import <string.h>

#pragma mark - 配置

static NSString *const PRCloudEndpoint = @"https://price-radar-jd.app.workbuddy.host";
static NSString *const PRCloudKey = @"wbpk_UB4Epa73fn65JbLDcgIzFN_qLR4j6ox0KWh26BS8YkTWaLYVSc26KAj";
static NSString *PRLocalPricesPath(void) {
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        path = docs.count ? [[docs objectAtIndex:0] stringByAppendingPathComponent:@"priceradar_prices.plist"]
                          : @"/var/mobile/Media/PriceRadar_prices.plist";
    });
    return path;
}
static NSString *const PRVersion = @"v8";
static NSString *const PRCatB64 = @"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";
static UIImage *PRCatImage(void) {
    static UIImage *img = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *d = [[NSData alloc] initWithBase64EncodedString:PRCatB64 options:0];
        img = [UIImage imageWithData:d];
    });
    return img;
}
static NSString *const PRAIModel = @"hy4flash-free";

#pragma mark - 日志（内存环形缓冲，不写被沙盒禁止的目录）

static NSMutableArray<NSString *> *PRLogBuffer = nil;
static void PRLog(NSString *msg) {
    if (!PRLogBuffer) PRLogBuffer = [NSMutableArray array];
    @synchronized (PRLogBuffer) {
        [PRLogBuffer addObject:msg];
        if (PRLogBuffer.count > 150) [PRLogBuffer removeObjectsInRange:NSMakeRange(0, PRLogBuffer.count - 150)];
    }
    NSLog(@"[PriceRadar] %@", msg);
}

#pragma mark - SKU 工具

static BOOL PRIsValidSKU(NSString *s) {
    if (!s || s.length < 7 || s.length > 14) return NO;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^\\d{7,14}$" options:0 error:nil];
    if ([re numberOfMatchesInString:s options:0 range:NSMakeRange(0, s.length)] != 1) return NO;
    if (s.length == 13 && [s hasPrefix:@"1"] && [s doubleValue] > 1000000000000.0) return NO;
    if (s.length == 10 && [s hasPrefix:@"1"] && [s doubleValue] > 1500000000.0 && [s doubleValue] < 2000000000.0) return NO;
    return YES;
}

// 从文本提取 skuId（支持双重 percent 编码的 openApp scheme / JSON body / 链接）
static NSString *PRExtractSKUFromText(NSString *s) {
    if (!s || s.length == 0) return nil;
    NSString *dec = [s stringByRemovingPercentEncoding] ?: s;
    NSString *dec2 = [dec stringByRemovingPercentEncoding] ?: dec;
    NSArray *pats = @[
        @"\"?skuId\"?\\s*[:=]\\s*\"?(\\d{7,14})\"?",
        @"\"?skuIds\"?\\s*[:=]\\s*\"?(\\d{7,14})",
        @"\"?wareId\"?\\s*[:=]\\s*\"?(\\d{7,14})\"?",
        @"item\\.(?:m\\.)?jd\\.com/(?:product/)?(\\d{7,14})",
        @"wareId=(\\d{7,14})",
    ];
    for (NSString *txt in @[dec2, dec, s]) {
        for (NSString *p in pats) {
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:0 error:nil];
            for (NSTextCheckingResult *m in [re matchesInString:txt options:0 range:NSMakeRange(0, txt.length)]) {
                if ([m numberOfRanges] >= 2) {
                    NSString *cand = [txt substringWithRange:[m rangeAtIndex:1]];
                    if (PRIsValidSKU(cand)) return cand;
                }
            }
        }
    }
    return nil;
}

static NSString *PRCapturedSKU = nil;
static NSString *PRManualSKU = nil;
static NSDate *PRManualSKUDate = nil;
static double PRManualPrice = 0;
static double PRCapturedPrice = 0;   // 从网络响应解析出的真实价格

#pragma mark - 云端价格 API

static void PRUploadPrice(NSString *sku, double price) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:@"%@/.cloud/database/rest/price_history", PRCloudEndpoint]]];
    req.HTTPMethod = @"POST";
    [req setValue:PRCloudKey forHTTPHeaderField:@"x-wb-webapp-access-key"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"return=minimal" forHTTPHeaderField:@"Prefer"];
    NSDictionary *body = @{@"sku": sku ?: @"unknown", @"price": @(price),
                           @"platform": @"jd", @"device_id": @"trollstore"};
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        PRLog([NSString stringWithFormat:@"上传价 sku=%@ price=%.2f HTTP=%ld err=%@",
               sku, price, (long)[(NSHTTPURLResponse *)resp statusCode], err.localizedDescription ?: @"none"]);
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
        NSMutableArray *result = [NSMutableArray array];
        if (!err && data) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json isKindOfClass:[NSArray class]])
                for (NSDictionary *row in (NSArray *)json)
                    if ([row isKindOfClass:[NSDictionary class]]) [result addObject:row];
        }
        PRLog([NSString stringWithFormat:@"读历史 sku=%@ 条数=%lu HTTP=%ld", sku, (unsigned long)result.count, (long)[(NSHTTPURLResponse *)resp statusCode]]);
        dispatch_async(dispatch_get_main_queue(), ^{ if (cb) cb(result); });
    }];
    [task resume];
}

#pragma mark - AI 组合领券分析（云端免密钥大模型，SSE 流式）

// 收集流里 delta.content，回调完整文本
typedef void (^PRResultCB)(NSString *answer, NSString *errMsg);
static void PRAskAI(NSString *prompt, PRResultCB cb) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:@"%@/.cloud/llm/chat/completions", PRCloudEndpoint]]];
    req.HTTPMethod = @"POST";
    [req setValue:PRCloudKey forHTTPHeaderField:@"x-wb-webapp-access-key"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"text/event-stream" forHTTPHeaderField:@"Accept"];
    NSDictionary *body = @{
        @"model": PRAIModel,
        @"stream": @YES,
        @"messages": @[
            @{@"role": @"system", @"content": @"你是京东购物省钱助手。根据提供的价格和券信息，用简洁中文给出：1)组合领券与下单建议 2)是否值得现在买 3)预计合理到手价区间。不要虚构不存在的券，100字以内。"},
            @{@"role": @"user", @"content": prompt}
        ]
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (err) { dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, err.localizedDescription); }); return; }
        if (code != 200) {
            NSString *e = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
            PRLog([NSString stringWithFormat:@"AI HTTP=%ld %@", (long)code, [e substringToIndex:MIN(e.length, 200)]]);
            NSString *msg = code == 429 ? @"AI 忙，稍后再试" : [NSString stringWithFormat:@"AI 请求失败(%ld)", (long)code];
            dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, msg); });
            return;
        }
        // 解析 SSE: 每行 data: {...}，取 choices[0].delta.content
        NSString *raw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
        NSMutableString *answer = [NSMutableString string];
        for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
            if (![line hasPrefix:@"data:"]) continue;
            NSString *payload = [[line substringFromIndex:5] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if ([payload isEqualToString:@"[DONE]"]) break;
            NSData *jd = [payload dataUsingEncoding:NSUTF8StringEncoding];
            id obj = [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil];
            if (![obj isKindOfClass:[NSDictionary class]]) continue;
            NSArray *choices = [obj objectForKey:@"choices"];
            if (![choices isKindOfClass:[NSArray class]] || choices.count == 0) continue;
            NSDictionary *delta = [[choices objectAtIndex:0] objectForKey:@"delta"];
            NSString *c = [delta isKindOfClass:[NSDictionary class]] ? [delta objectForKey:@"content"] : nil;
            if ([c isKindOfClass:[NSString class]]) [answer appendString:c];
        }
        PRLog([NSString stringWithFormat:@"AI 回复长度=%lu", (unsigned long)answer.length]);
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(answer.length ? answer : nil, answer.length ? nil : @"AI 未返回内容");
        });
    }];
    [task resume];
}

#pragma mark - 本地价格缓存

static void PRSaveLocalPrice(NSString *sku, double price) {
    @try {
        NSMutableDictionary *all = [[NSMutableDictionary alloc] initWithContentsOfFile:PRLocalPricesPath()] ?: [NSMutableDictionary dictionary];
        NSMutableArray *arr = [[all objectForKey:sku] mutableCopy] ?: [NSMutableArray array];
        [arr addObject:@{@"p":@(price), @"t":[NSDate date]}];
        if (arr.count > 1000) [arr removeObjectsInRange:NSMakeRange(0, arr.count-1000)];
        [all setObject:arr forKey:sku];
        BOOL ok = [all writeToFile:PRLocalPricesPath() atomically:YES]; PRLog([NSString stringWithFormat:@"本地缓存写入%@", ok?@"成功":@"失败"]);
    } @catch (NSException *e) { PRLog(@"本地保存失败"); }
}

#pragma mark - 从商品页提取 SKU / 价格

static double PRScanPriceRec(UIView *v, NSMutableSet *seen) {
    if (!v || [seen containsObject:v]) return 0;
    [seen addObject:v];
    double best = 0;
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)v).text ?: @"";
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,6}\\.\\d{2})" options:0 error:nil];
        for (NSTextCheckingResult *m in [re matchesInString:t options:0 range:NSMakeRange(0, t.length)]) {
            double val = [[t substringWithRange:[m rangeAtIndex:1]] doubleValue];
            if (val > best && val < 1000000.0) best = val;
        }
    }
    for (UIView *sub in v.subviews) { double s = PRScanPriceRec(sub, seen); if (s > best) best = s; }
    return best;
}
// 按 SKU 读取上次记住的价格（半自动核心：手动填一次，以后自动带出）
static double PRCachedPriceForSKU(NSString *sku) {
    if (!PRIsValidSKU(sku)) return 0;
    NSDictionary *all = [NSDictionary dictionaryWithContentsOfFile:PRLocalPricesPath()];
    NSArray *arr = [all objectForKey:sku];
    if (![arr isKindOfClass:[NSArray class]] || arr.count == 0) return 0;
    NSDictionary *last = [arr lastObject];
    double p = [[last objectForKey:@"p"] doubleValue];
    return (p > 0 && p < 1000000) ? p : 0;
}

static double PRScanPriceFromView(UIView *v) { return PRScanPriceRec(v, [NSMutableSet set]); }

static NSString *PRScanSKUFromView(UIView *v, NSMutableSet *seen) {
    if (!v || [seen containsObject:v]) return nil;
    [seen addObject:v];
    if ([v isKindOfClass:[UILabel class]]) {
        NSString *s = PRExtractSKUFromText(((UILabel *)v).text ?: @"");
        if (s) return s;
    }
    for (UIView *sub in v.subviews) { NSString *s = PRScanSKUFromView(sub, seen); if (s) return s; }
    return nil;
}

static NSString *PRDeepFindSKU(id obj, NSMutableSet *visited, int depth) {
    if (!obj || depth > 5 || [visited containsObject:obj]) return nil;
    if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]]) return nil;
    [visited addObject:obj];
    Class c = [obj class];
    NSString *cls = NSStringFromClass(c);
    if ([cls hasPrefix:@"UI"] || [cls hasPrefix:@"NS"] || [cls isEqualToString:@"UIView"]) return nil;
    while (c && c != [NSObject class]) {
        unsigned int n = 0;
        Ivar *ivars = class_copyIvarList(c, &n);
        NSString *found = nil;
        for (unsigned int i = 0; i < n && !found; i++) {
            NSString *name = [NSString stringWithUTF8String:ivar_getName(ivars[i]) ?: ""];
            const char *type = ivar_getTypeEncoding(ivars[i]);
            BOOL isObj = (type && type[0] == '@');
            BOOL keyish = ([name rangeOfString:@"sku" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                           [name rangeOfString:@"ware" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                           [name rangeOfString:@"goodId" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                           [name rangeOfString:@"productId" options:NSCaseInsensitiveSearch].location != NSNotFound);
            @try {
                id val = [obj valueForKey:name];
                if (!val) continue;
                if (keyish) {
                    NSString *cand = [val isKindOfClass:[NSString class]] ? (NSString *)val :
                                     ([val isKindOfClass:[NSNumber class]] ? [val stringValue] : nil);
                    if (PRIsValidSKU(cand)) { found = cand; break; }
                }
                if (isObj && val != obj) {
                    NSString *deep = PRDeepFindSKU(val, visited, depth + 1);
                    if (deep) { found = deep; break; }
                }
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
    NSString *s = PRDeepFindSKU(vc, [NSMutableSet set], 0);
    if (s) { PRLog([NSString stringWithFormat:@"SKU来自model深挖=%@", s]); PRCapturedSKU = s; return s; }
    s = PRScanSKUFromView(view, [NSMutableSet set]);
    if (s) { PRLog([NSString stringWithFormat:@"SKU来自view=%@", s]); PRCapturedSKU = s; return s; }
    return nil;
}

#pragma mark - 悬浮面板

@interface PRPanelView : UIView <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSString *sku;
@property (nonatomic, assign) double price;
@property (nonatomic, weak) UIViewController *hostVC;
@end

@implementation PRPanelView {
    UILabel *_title, *_info;
    UITableView *_menu;
    NSArray<NSString *> *_items;
}

- (instancetype)initWithSKU:(NSString *)sku price:(double)price host:(UIViewController *)host {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _sku = sku; _price = price; _hostVC = host;
        _items = @[@"记录当前价到云端", @"查看历史价最低", @"算最优到手价", @"手动设置 SKU / 价格（记住）", @"导出诊断日志"];
        self.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.97];
        self.layer.cornerRadius = 16; self.clipsToBounds = YES;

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
        _menu.rowHeight = 42;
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
    if (PRCapturedPrice > 0) self.price = PRCapturedPrice;
    _info.text = [NSString stringWithFormat:@"SKU:%@  当前价:¥%.2f", self.sku ?: @"未识别", self.price];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _items.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"cell" forIndexPath:ip];
    c.textLabel.text = _items[ip.row];
    c.textLabel.textColor = [UIColor whiteColor];
    c.backgroundColor = [UIColor clearColor]; c.selectionStyle = UITableViewCellSelectionStyleGray;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    switch (ip.row) {
        case 0: [self actionRecord]; break;
        case 1: [self actionHistory]; break;
        case 2: [self actionBestPrice]; break;
        case 3: [self actionManual]; break;
        case 4: [self actionDiagnostics]; break;
    }
}

- (void)actionRecord {
    if (!PRIsValidSKU(_sku) || self.price <= 0 || self.price >= 1000000) {
        [self alert:@"无法记录" msg:@"没识别到 SKU 或价格，请先手动设置"]; return;
    }
    PRSaveLocalPrice(_sku, _price); PRUploadPrice(_sku, _price);
    [self alert:@"已记录" msg:[NSString stringWithFormat:@"SKU %@ 当前价 ¥%.2f 已上报云端", _sku, _price]];
}

- (void)actionHistory {
    if (!_sku) { [self alert:@"无法查询" msg:@"没识别到 SKU，请手动设置"]; return; }
    [self alert:@"查询中" msg:@"正在从云端读取历史价…"];
    __weak typeof(self) weak = self;
    PRFetchHistory(_sku, ^(NSArray<NSDictionary *> *points) {
        if (points.count == 0) { [weak alert:@"暂无历史" msg:@"这个 SKU 还没有价格记录。先手动设置价格，再点\"记录当前价\"；多点几次不同时段的价格，就能算出历史最低。"]; return; }
        NSMutableArray *prices = [NSMutableArray array];
        double min30 = DBL_MAX, minAll = DBL_MAX;
        NSDate *now = [NSDate date];
        for (NSDictionary *row in points) {
            double p = [[row objectForKey:@"price"] doubleValue];
            if (p <= 0 || p >= 1000000) continue;
            [prices addObject:@(p)];
            if (p < minAll) minAll = p;
            NSDate *d = [self parseDate:[row objectForKey:@"created_at"]];
            if (d && [now timeIntervalSinceDate:d] <= 30*86400 && p < min30) min30 = p;
        }
        if (prices.count == 0) { [weak alert:@"数据异常" msg:@"云端价格数据异常，请重新记录"]; return; }
        double avg = [[prices valueForKeyPath:@"@avg.self"] doubleValue];
        [weak alert:@"历史价格" msg:[NSString stringWithFormat:@"共 %lu 条记录\n最低价:¥%.2f\n30天最低:¥%.2f\n平均价:¥%.2f\n当前价:¥%.2f",
            (unsigned long)prices.count, minAll, min30==DBL_MAX?0:min30, avg, self.price]];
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

#pragma mark - 领券（H5 注入 + 原生兜底）

static NSString *const PRWebURLKey = @"PRWebURLKey";
static NSString *const PRCouponJS = @"(function(){var n=0;var el=document.querySelectorAll('button,a,div,span,li');for(var i=0;i<el.length;i++){var t=(el[i].innerText||el[i].textContent||'').trim();if(t&&t.length<12&&(t.indexOf('领取')>=0||t.indexOf('领券')>=0||t.indexOf('马上领')>=0||t.indexOf('立即领取')>=0)){try{if(el[i].click){el[i].click();n++;}}catch(e){}}}return n;})()";

static int PRInjectCouponJS(UIView *v, NSMutableSet *seen, int depth) {
    if (!v || depth > 14 || [seen containsObject:v]) return 0;
    [seen addObject:v];
    int count = 0;
    Class webCls = objc_getClass("WKWebView");
    if (webCls && [v isKindOfClass:webCls]) {
        NSString *url = objc_getAssociatedObject(v, &PRWebURLKey) ?: @"";
        if ([url rangeOfString:@"coupon"].location != NSNotFound ||
            [url rangeOfString:@"Coupon"].location != NSNotFound ||
            [url rangeOfString:@"quanyi"].location != NSNotFound ||
            [url rangeOfString:@"rights"].location != NSNotFound) {
            SEL ev = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
            if ([v respondsToSelector:ev]) {
                @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                    [v performSelector:ev withObject:PRCouponJS withObject:^(id result, NSError *err) {
                        PRLog([NSString stringWithFormat:@"H5领券点击结果=%@ err=%@", result, err.localizedDescription ?: @"none"]);
                    }];
#pragma clang diagnostic pop
                    count++;
                } @catch (NSException *e) { PRLog([NSString stringWithFormat:@"JS注入异常:%@", e.reason]); }
            }
        }
    }
    for (UIView *sub in v.subviews) count += PRInjectCouponJS(sub, seen, depth+1);
    return count;
}

static int PRReceiveCouponsInView(UIView *v, NSMutableSet *seen, int depth) {
    if (!v || depth > 14 || [seen containsObject:v]) return 0;
    [seen addObject:v];
    int count = 0;
    NSString *cls = NSStringFromClass([v class]);
    if ([cls rangeOfString:@"CouponContentCell"].location != NSNotFound ||
        [cls rangeOfString:@"CouponCell"].location != NSNotFound) {
        SEL sel = NSSelectorFromString(@"_receiveCoupon");
        if ([v respondsToSelector:sel]) {
            @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                [v performSelector:sel];
#pragma clang diagnostic pop
                count++; PRLog([NSString stringWithFormat:@"原生券cell:%@", cls]);
            } @catch (NSException *e) {}
        }
    }
    for (UIView *sub in v.subviews) count += PRReceiveCouponsInView(sub, seen, depth+1);
    return count;
}

// 实际执行领券动作，完成后回调领到的动作数
- (void)runCouponActions:(void (^)(int count))done {
    id vc = self.hostVC;
    __weak typeof(self) weak = self;
    __block int triggered = 0;

    NSArray *autoSels = @[@"handleAutoGetCouponBusiness", @"pd_dwAutoReceiveCoupon", @"tryInvokeAutoReceiveCouponViaDongWorker"];
    for (NSString *sn in autoSels) {
        SEL s = NSSelectorFromString(sn);
        if ([vc respondsToSelector:s]) {
            @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                [vc performSelector:s];
#pragma clang diagnostic pop
                triggered++; PRLog([NSString stringWithFormat:@"触发自动领券:%@", sn]);
            } @catch (NSException *e) {}
        }
    }
    SEL pop = NSSelectorFromString(@"showQuanYiPopViewAgain");
    if ([vc respondsToSelector:pop]) {
        @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [vc performSelector:pop];
#pragma clang diagnostic pop
        } @catch (NSException *e) {}
    }
    for (int round = 1; round <= 4; round++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(round * 0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIWindow *w = weak.hostVC.view.window ?: [UIApplication sharedApplication].keyWindow;
            if (w) {
                int h5 = PRInjectCouponJS(w, [NSMutableSet set], 0);
                int native = PRReceiveCouponsInView(w, [NSMutableSet set], 0);
                triggered += h5 + native;
                PRLog([NSString stringWithFormat:@"第%d轮 H5券=%d 原生券=%d", round, h5, native]);
            }
            if (round == 4 && done) done(triggered);
        });
    }
}

- (void)actionCoupons {
    __weak typeof(self) weak = self;
    [self runCouponActions:^(int count) {
        [weak alert:@"一键组合领券" msg:[NSString stringWithFormat:@"已触发 %d 个领券动作，请看京东页面结果。\n\n想让 AI 帮你算组合和最优购买时机，点「🤖 AI 组合领券分析」。", count]];
    }];
}

// AI 组合领券分析：先领券，再结合历史价让大模型给建议
- (void)actionAICoupons {
    __weak typeof(self) weak = self;
    [self alert:@"AI 分析中" msg:@"正在领券并请求大模型分析，稍候…"];
    [self runCouponActions:^(int count) {
        // 取历史最低价作为上下文
        NSString *sku = weak.sku ?: @"未知";
        double current = weak.price;
        PRFetchHistory(sku, ^(NSArray<NSDictionary *> *points) {
            double minAll = DBL_MAX;
            int n = 0;
            for (NSDictionary *row in points) {
                double p = [[row objectForKey:@"price"] doubleValue];
                if (p > 0 && p < 1000000) { n++; if (p < minAll) minAll = p; }
            }
            NSString *hist = (n > 0 && minAll != DBL_MAX)
                ? [NSString stringWithFormat:@"历史最低 ¥%.2f（%d 条记录）", minAll, n]
                : @"历史价数据不足";
            NSString *prompt = [NSString stringWithFormat:
                @"京东商品 SKU %@，当前价 ¥%.2f，%@。已自动尝试领取 %d 张券。请给出组合领券和最优购买建议。",
                sku, current, hist, count];
            PRAskAI(prompt, ^(NSString *answer, NSString *errMsg) {
                if (answer) {
                    [weak alert:@"🤖 AI 组合领券建议" msg:[NSString stringWithFormat:@"当前价 ¥%.2f · %@ · 已领 %d 券\n\n%@", current, hist, count, answer]];
                } else {
                    [weak alert:@"AI 分析失败" msg:errMsg ?: @"未知错误"];
                }
            });
        });
    }];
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
            [weak alert:@"最优购买建议" msg:[NSString stringWithFormat:@"当前 ¥%.2f\n\n历史价格数据不足（仅 %lu 条有效记录）。", self.price, (unsigned long)valid.count]];
            return;
        }
        double minAll = DBL_MAX;
        for (NSNumber *n in valid) { double p = [n doubleValue]; if (p < minAll) minAll = p; }
        NSString *verdict;
        if (self.price <= minAll * 1.02) verdict = @"✅ 接近历史最低，适合入手";
        else if (self.price <= minAll * 1.10) verdict = @"⚠️ 略高于最低价，可再等等";
        else verdict = [NSString stringWithFormat:@"❌ 比最低价高 %.0f%%，建议等降价", (self.price/minAll-1)*100];
        [weak alert:@"最优购买建议" msg:[NSString stringWithFormat:@"当前 ¥%.2f / 历史最低 ¥%.2f\n\n%@", self.price, minAll, verdict]];
    });
}

- (void)actionManual {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"手动设置"
        message:@"sku 是 item.jd.com/ 后面的数字" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"SKU"; tf.text = self.sku ?: @""; tf.keyboardType = UIKeyboardTypeNumberPad; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"价格"; tf.keyboardType = UIKeyboardTypeDecimalPad; tf.text = self.price>0?[NSString stringWithFormat:@"%.2f",self.price]:@""; }];
    __weak typeof(self) weak = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *sku = ac.textFields[0].text ?: @"";
        double pr = [ac.textFields[1].text doubleValue];
        if (!PRIsValidSKU(sku)) { [weak alert:@"SKU 无效" msg:@"SKU 必须是 7-14 位纯数字"]; return; }
        weak.sku = sku; weak.price = pr;
        PRManualSKU = sku; PRManualSKUDate = [NSDate date]; PRManualPrice = pr;
        PRSaveLocalPrice(sku, pr);   // 按 SKU 永久记住，下次自动带出
        [weak refreshInfo];
        [weak alert:@"已记住" msg:[NSString stringWithFormat:@"SKU %@ 价格 ¥%.2f 已保存，下次打开自动带出。\n\n现在可以点\"记录当前价到云端\"开始累积历史价。", sku, pr]];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentOnTop:ac];
}

- (void)actionDiagnostics {
    NSString *log = @"";
    @synchronized (PRLogBuffer) { log = [PRLogBuffer componentsJoinedByString:@"\n"]; }
    if (log.length > 650) log = [log substringFromIndex:log.length - 650];
    NSString *info = [NSString stringWithFormat:@"版本:%@\n捕获SKU:%@\n手动SKU:%@\n面板SKU:%@\n价格:%.2f\n\n--- 日志 ---\n%@",
        PRVersion, PRCapturedSKU ?: @"无", PRManualSKU ?: @"无", self.sku ?: @"无", self.price, log.length?log:@"(无)"];
    [self alert:@"诊断信息" msg:info];
}

- (void)presentOnTop:(UIAlertController *)ac {
    UIWindow *win = [UIApplication sharedApplication].keyWindow;
    UIViewController *top = win.rootViewController;
    while (top && top.presentedViewController) top = top.presentedViewController;
    if (top) [top presentViewController:ac animated:YES completion:nil];
}
- (void)alert:(NSString *)title msg:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    dispatch_async(dispatch_get_main_queue(), ^{ [self presentOnTop:ac]; });
}
@end

#pragma mark - 悬浮按钮

@interface PRFloatButton : UIButton
@end
static BOOL PRFloatDidDrag = NO;
@implementation PRFloatButton
- (void)pr_drag:(UIPanGestureRecognizer *)g {
    UIView *v = self.superview;
    if (!v) return;
    CGPoint t = [g translationInView:v];
    CGPoint c = self.center;
    c.x += t.x; c.y += t.y;
    CGFloat half = self.bounds.size.width/2;
    c.x = MAX(half+2, MIN(v.bounds.size.width-half-2, c.x));
    c.y = MAX(half+60, MIN(v.bounds.size.height-half-70, c.y));
    self.center = c;
    [g setTranslation:CGPointZero inView:v];
    if (g.state == UIGestureRecognizerStateChanged) PRFloatDidDrag = YES;
    if (g.state == UIGestureRecognizerStateEnded) {
        [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(c) forKey:@"PRFloatCenter"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ PRFloatDidDrag = NO; });
    }
}
@end

static void PRShowPanel(UIViewController *vc) {
    for (UIView *v in vc.view.subviews)
        if ([v isKindOfClass:[PRPanelView class]]) { [v removeFromSuperview]; return; }
    NSString *sku = PRFindSKU(vc, vc.view);
    double price = PRCachedPriceForSKU(sku);
    if (price <= 0) price = PRCapturedPrice > 0 ? PRCapturedPrice : PRScanPriceFromView(vc.view);
    if (price <= 0 && PRManualSKUDate && [[NSDate date] timeIntervalSinceDate:PRManualSKUDate] < 300) price = PRManualPrice;
    PRPanelView *panel = [[PRPanelView alloc] initWithSKU:sku price:price host:vc];
    CGFloat w = MIN(360, vc.view.bounds.size.width - 32);
    panel.frame = CGRectMake((vc.view.bounds.size.width - w)/2, 90, w, 400);
    [vc.view addSubview:panel];
    PRLog([NSString stringWithFormat:@"面板打开 sku=%@ price=%.2f", sku, price]);
}

#pragma mark - Hook 商品页

static void (*orig_viewDidAppear)(id, SEL, BOOL) = NULL;
static void PR_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_viewDidAppear) orig_viewDidAppear(self, _cmd, animated);
    Class productCls = objc_getClass("WareInfoViewController");
    if (!productCls || ![self isKindOfClass:productCls]) return;
    UIViewController *vc = (UIViewController *)self;
    @try {
        CGFloat size = 44;
        PRFloatButton *btn = nil;
        for (UIView *v in vc.view.subviews)
            if ([v isKindOfClass:[PRFloatButton class]]) { btn = (PRFloatButton *)v; break; }
        if (!btn) {
            btn = [PRFloatButton buttonWithType:UIButtonTypeCustom];
            btn.layer.cornerRadius = size/2;
            btn.clipsToBounds = YES;
            btn.backgroundColor = [UIColor clearColor];
            [btn setImage:PRCatImage() forState:UIControlStateNormal];
            btn.imageView.contentMode = UIViewContentModeScaleAspectFill;
            btn.layer.shadowColor = [UIColor blackColor].CGColor;
            btn.layer.shadowOpacity = 0.5; btn.layer.shadowRadius = 4;
            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:btn action:@selector(pr_drag:)];
            [btn addGestureRecognizer:pan];
            [vc.view addSubview:btn];
            [btn addTarget:vc action:@selector(pr_onFloatTap) forControlEvents:UIControlEventTouchUpInside];
        }
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"PRFloatCenter"];
        CGPoint c = saved ? CGPointFromString(saved) : CGPointMake(vc.view.bounds.size.width - size/2 - 12, vc.view.bounds.size.height - size/2 - 80);
        if (c.x < size/2 || c.x > vc.view.bounds.size.width - size/2) c.x = vc.view.bounds.size.width - size/2 - 12;
        if (c.y < size/2+60 || c.y > vc.view.bounds.size.height - size/2 - 60) c.y = vc.view.bounds.size.height - size/2 - 80;
        btn.bounds = CGRectMake(0, 0, size, size);
        btn.center = c;
    } @catch (NSException *e) { PRLog(@"注入按钮异常"); }
}
static void PR_onFloatTap(id self, SEL _cmd) {
    if (PRFloatDidDrag) { PRFloatDidDrag = NO; return; }
    PRShowPanel((UIViewController *)self);
}

#pragma mark - Hook 网络/Scheme/WebView 捕获 SKU

// 从网络响应 JSON 解析真实价格（京东 wareBusiness / price 接口）
static void PRParsePriceFromData(NSData *data, NSURLResponse *resp) {
    if (!data || data.length < 30 || data.length > 3*1024*1024) return;
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!s) return;
    // 只处理可能是价格接口的响应
    NSString *u = resp.URL.absoluteString ?: @"";
    BOOL isPriceAPI = ([u rangeOfString:@"price"].location != NSNotFound ||
                       [u rangeOfString:@"wareBusiness"].location != NSNotFound ||
                       [s rangeOfString:@"jdPrice"].location != NSNotFound ||
                       [s rangeOfString:@"priceInfo"].location != NSNotFound);
    BOOL isPriceGuard = isPriceAPI;
    (void)isPriceGuard;
    if (!isPriceGuard) return;
    // 记录响应片段用于诊断（含价格关键词才记）
    BOOL hasPriceKey = ([s rangeOfString:@"jdPrice"].location != NSNotFound) ||
                       ([s rangeOfString:@"\"p\""].location != NSNotFound) ||
                       ([s rangeOfString:@"priceInfo"].location != NSNotFound);
    if (hasPriceKey) {
        NSString *tag = [u componentsSeparatedByString:@"?"].firstObject ?: u;
        NSString *snippet = s.length > 500 ? [s substringToIndex:500] : s;
        PRLog([NSString stringWithFormat:@"价格响应 %@ => %@", [tag substringToIndex:MIN(tag.length,90)], snippet]);
    }
    // 按可信度提取价格字段
    NSArray *pats = @[
        @"\"jdPrice\"\\s*:\\s*\"?([0-9]+\\.?[0-9]*)",
        @"\"price\"\\s*:\\s*\"?([0-9]+\\.?[0-9]*)",
        @"\"p\"\\s*:\\s*\"?([0-9]+\\.?[0-9]*)",
        @"\"mprice\"\\s*:\\s*\"?([0-9]+\\.?[0-9]*)",
    ];
    for (NSString *pstr in pats) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pstr options:0 error:nil];
        NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
        if (m && [m numberOfRanges] >= 2) {
            double v = [[s substringWithRange:[m rangeAtIndex:1]] doubleValue];
            if (v > 0.5 && v < 500000) {
                if (fabs(PRCapturedPrice - v) > 0.001)
                    PRLog([NSString stringWithFormat:@"价格捕获=%.2f 字段=%@", v, pstr]);
                PRCapturedPrice = v;
                return;
            }
        }
    }
}

static void PRParseSKUFromRequest(NSURLRequest *req) {
    if (PRIsValidSKU(PRCapturedSKU)) return;
    NSString *s = PRExtractSKUFromText(req.URL.absoluteString ?: @"");
    if (!s && req.HTTPBody) {
        NSString *body = [[NSString alloc] initWithData:req.HTTPBody encoding:NSUTF8StringEncoding];
        s = PRExtractSKUFromText(body);
        if (s) PRLog(@"SKU来自POST body");
    }
    if (s && ![s isEqualToString:PRCapturedSKU]) { PRCapturedSKU = s; PRLog([NSString stringWithFormat:@"捕获SKU(网络)=%@", s]); }
}

typedef void (^PRNetCB)(NSData *, NSURLResponse *, NSError *);
static NSURLSessionDataTask *(*orig_dataTaskCB)(id, SEL, NSURLRequest *, PRNetCB) = NULL;
static NSURLSessionDataTask *PR_dataTaskCB(id self, SEL _cmd, NSURLRequest *req, PRNetCB cb) {
    PRParseSKUFromRequest(req);
    PRNetCB wrapped = nil;
    if (cb) {
        PRNetCB inner = [cb copy];
        wrapped = ^(NSData *data, NSURLResponse *resp, NSError *error) {
            PRParsePriceFromData(data, resp);
            inner(data, resp, error);
        };
    }
    return orig_dataTaskCB ? orig_dataTaskCB(self, _cmd, req, wrapped) : nil;
}
static NSURLSessionDataTask *(*orig_dataTask)(id, SEL, NSURLRequest *) = NULL;
static NSURLSessionDataTask *PR_dataTask(id self, SEL _cmd, NSURLRequest *req) {
    PRParseSKUFromRequest(req);
    return orig_dataTask ? orig_dataTask(self, _cmd, req) : nil;
}

// openURL:options:completionHandler: —— 真机证实 SKU 在 openApp scheme 里
static BOOL (*orig_openURL_opts)(id, SEL, NSURL *, NSDictionary *, id) = NULL;
static BOOL PR_openURL_opts(id self, SEL _cmd, NSURL *url, NSDictionary *opts, id completion) {
    if (!PRIsValidSKU(PRCapturedSKU)) {
        NSString *s = PRExtractSKUFromText(url.absoluteString ?: @"");
        if (s) { PRCapturedSKU = s; PRLog([NSString stringWithFormat:@"捕获SKU(openURL)=%@", s]); }
    }
    return orig_openURL_opts ? orig_openURL_opts(self, _cmd, url, opts, completion) : NO;
}
static BOOL (*orig_openURL)(id, SEL, NSURL *) = NULL;
static BOOL PR_openURL(id self, SEL _cmd, NSURL *url) {
    if (!PRIsValidSKU(PRCapturedSKU)) {
        NSString *s = PRExtractSKUFromText(url.absoluteString ?: @"");
        if (s) { PRCapturedSKU = s; PRLog([NSString stringWithFormat:@"捕获SKU(openURL2)=%@", s]); }
    }
    return orig_openURL ? orig_openURL(self, _cmd, url) : NO;
}

// WKWebView loadRequest —— 记录券 H5 URL
static void (*orig_loadRequest)(id, SEL, NSURLRequest *) = NULL;
static void PR_loadRequest(id self, SEL _cmd, NSURLRequest *req) {
    NSString *u = req.URL.absoluteString ?: @"";
    objc_setAssociatedObject(self, &PRWebURLKey, u, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!PRIsValidSKU(PRCapturedSKU)) {
        NSString *s = PRExtractSKUFromText(u);
        if (s) { PRCapturedSKU = s; PRLog([NSString stringWithFormat:@"捕获SKU(webview)=%@", s]); }
    }
    if (orig_loadRequest) orig_loadRequest(self, _cmd, req);
}

#pragma mark - 构造注入

__attribute__((constructor)) static void PRInit(void) {
    PRLog(@"PriceRadar v8 已加载");
    Class vcClass = objc_getClass("WareInfoViewController");
    if (!vcClass) { PRLog(@"未找到 WareInfoViewController"); return; }

    class_addMethod(vcClass, @selector(pr_onFloatTap), (IMP)PR_onFloatTap, "v@:");

    Method m = class_getInstanceMethod(vcClass, @selector(viewDidAppear:));
    if (m) { orig_viewDidAppear = (void (*)(id, SEL, BOOL))method_setImplementation(m, (IMP)PR_viewDidAppear); PRLog(@"hook viewDidAppear 成功"); }

    Class sessCls = [NSURLSession class];
    Method net = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:completionHandler:));
    if (net) { IMP prev = method_setImplementation(net, (IMP)PR_dataTaskCB); memcpy(&orig_dataTaskCB, &prev, sizeof(orig_dataTaskCB)); PRLog(@"hook NSURLSession(带CB)"); }
    Method net2 = class_getInstanceMethod(sessCls, @selector(dataTaskWithRequest:));
    if (net2) { IMP prev = method_setImplementation(net2, (IMP)PR_dataTask); memcpy(&orig_dataTask, &prev, sizeof(orig_dataTask)); PRLog(@"hook NSURLSession(无CB)"); }

    Class appCls = [UIApplication class];
    Method ou1 = class_getInstanceMethod(appCls, @selector(openURL:options:completionHandler:));
    if (ou1) { IMP prev = method_setImplementation(ou1, (IMP)PR_openURL_opts); memcpy(&orig_openURL_opts, &prev, sizeof(orig_openURL_opts)); PRLog(@"hook openURL:options: 成功"); }
    Method ou2 = class_getInstanceMethod(appCls, @selector(openURL:));
    if (ou2) { IMP prev = method_setImplementation(ou2, (IMP)PR_openURL); memcpy(&orig_openURL, &prev, sizeof(orig_openURL)); PRLog(@"hook openURL: 成功"); }

    Class webCls = objc_getClass("WKWebView");
    if (webCls) {
        Method lr = class_getInstanceMethod(webCls, @selector(loadRequest:));
        if (lr) { IMP prev = method_setImplementation(lr, (IMP)PR_loadRequest); memcpy(&orig_loadRequest, &prev, sizeof(orig_loadRequest)); PRLog(@"hook WKWebView loadRequest 成功"); }
    }
}
