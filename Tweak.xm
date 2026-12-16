/*
 * TaoPriceRadar v1 —— 淘宝商品页悬浮面板（自包含，不依赖 substrate）
 *
 * 架构（参考 25mao「淘宝优惠券」deb 反编译结果，但数据全走自己的云端）：
 *  - hook TBXDetailViewController viewDidAppear 注入小猫悬浮按钮（该类在淘宝10.70确认存在）
 *  - itemId 三重兜底抓取：openURL scheme / MTop 网络请求 / VC ivar 深度递归
 *  - 历史价、最优价走自己的云端 price_history 表(platform=taobao)，不碰任何第三方服务器
 *  - 自包含 ObjC runtime method_setImplementation，巨魔/TrollFools 注入环境可用
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <float.h>
#import <string.h>

#pragma mark - 配置
static NSString *const PRCloudEndpoint = @"https://price-radar-jd.app.workbuddy.host";
static NSString *const PRCloudKey = @"wbpk_UB4Epa73fn65JbLDcgIzFN_qLR4j6ox0KWh26BS8YkTWaLYVSc26KAj";
static NSString *const PRVersion = @"TB-v11";
static NSString *const PRPlatform = @"taobao";
// 免密钥公开查券接口（羊毛线报 qlnode），实测可按真实商品链接返回券/券后价/领券链接
static NSString *const PRCouponEndpoint = @"https://api.qlnode.com/mcp/promotion";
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
static NSString *PRLocalPricesPath(void) {
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        path = docs.count ? [[docs objectAtIndex:0] stringByAppendingPathComponent:@"taoprice_prices.plist"]
                          : @"/var/mobile/Media/taoprice_prices.plist";
    });
    return path;
}

#pragma mark - 日志（内存环形缓冲）
static NSMutableArray<NSString *> *PRLogBuffer = nil;
static void PRLog(NSString *msg) {
    if (!PRLogBuffer) PRLogBuffer = [NSMutableArray array];
    NSString *line = [NSString stringWithFormat:@"[%@] %@", PRVersion, msg ?: @""];
    [PRLogBuffer addObject:line];
    if (PRLogBuffer.count > 200) [PRLogBuffer removeObjectsInRange:NSMakeRange(0, PRLogBuffer.count-200)];
    NSLog(@"[TaoPriceRadar] %@", line);
}
static NSString *PRAllLogs(void) {
    if (!PRLogBuffer) return @"(暂无日志)";
    return [PRLogBuffer componentsJoinedByString:@"\n"];
}

#pragma mark - itemId 校验与提取
static BOOL PRIsValidItemId(NSString *s) {
    // 淘宝真实商品ID为 11-15 位；10位及以下是埋点/计数器/时间戳片段，必须排除
    if (!s || s.length < 11 || s.length > 15) return NO;
    const char *c = s.UTF8String;
    for (NSUInteger i=0;i<s.length;i++) if (c[i]<'0'||c[i]>'9') return NO;
    // 排除13位毫秒时间戳(2017-2030年为 15xx/16xx/17xx/18xx 开头)；真实商品ID如 1024663147471 要放行
    if (s.length==13) {
        NSString *p2 = [s substringToIndex:2];
        if ([p2 isEqualToString:@"15"] || [p2 isEqualToString:@"16"] || [p2 isEqualToString:@"17"] || [p2 isEqualToString:@"18"]) return NO;
    }
    if (s.length==11 && [s hasPrefix:@"1797"]) return NO;
    return YES;
}
// 从任意文本里找淘宝商品ID（item.htm?id=xxx / itemId=xxx / 纯数字串）
static NSString *PRExtractItemId(NSString *s) {
    if (!s || s.length < 6) return nil;
    // 1) 优先 URL 参数形式
    NSArray *pats = @[
        @"item\\.htm\\?id=([0-9]{9,15})",
        @"[?&]id=([0-9]{9,15})",
        @"itemId[\"']?\\s*[:=]\\s*[\"']?([0-9]{9,15})",
        @"item_id[\"']?\\s*[:=]\\s*[\"']?([0-9]{9,15})",
        @"goodsId[\"']?\\s*[:=]\\s*[\"']?([0-9]{9,15})"
    ];
    for (NSString *p in pats) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0,s.length)];
        if (m && m.numberOfRanges>=2) {
            NSString *v = [s substringWithRange:[m rangeAtIndex:1]];
            if (PRIsValidItemId(v)) return v;
        }
    }
    // 2) 兜底：找所有 9-15 位数字串，取第一个合法的（排除时间戳）
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"[0-9]{9,15}" options:0 error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:s options:0 range:NSMakeRange(0,s.length)]) {
        NSString *v = [s substringWithRange:m.range];
        if (PRIsValidItemId(v)) return v;
    }
    return nil;
}

// 按正则数组依次匹配，取第一个合法商品ID（不做纯数字兜底，避免误抓）
static NSString *PRFindIdByPatterns(NSString *s, NSArray *pats) {
    if (!s || !s.length) return nil;
    for (NSString *p in pats) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0,s.length)];
        if (m && m.numberOfRanges>=2) {
            NSString *v = [s substringWithRange:[m rangeAtIndex:1]];
            if (PRIsValidItemId(v)) return v;
        }
    }
    return nil;
}
// 严格从淘宝/天猫 URL 里取主商品ID：只认 item 页的 id 参数、或 mtop/h5api 请求参数里的 itemId/itemNumId
static NSString *PRItemIdFromURLStrict(NSURL *url) {
    if (!url) return nil;
    NSString *host = (url.host ?: @"").lowercaseString;
    BOOL isTb = [host hasSuffix:@"taobao.com"] || [host hasSuffix:@"tmall.com"] || [host hasSuffix:@"tb.cn"];
    if (!isTb) return nil;
    NSString *raw = url.absoluteString ?: @"";
    NSString *ls = raw.lowercaseString;
    BOOL isItemPage = ([ls rangeOfString:@"item.htm"].location != NSNotFound) ||
                      [host hasPrefix:@"item."] || [host hasPrefix:@"detail."] ||
                      [host hasPrefix:@"h5.m.taobao"] || [host hasPrefix:@"m.tb.cn"];
    if (isItemPage) {
        NSString *v = PRFindIdByPatterns(raw, @[@"[?&]id=([0-9]{9,15})",
                                                @"[?&]itemId=([0-9]{9,15})",
                                                @"[?&]item_id=([0-9]{9,15})"]);
        if (v) return v;
    }
    if ([host rangeOfString:@"h5api"].location != NSNotFound ||
        [host rangeOfString:@"mtop"].location != NSNotFound ||
        [host rangeOfString:@"wapa"].location != NSNotFound ||
        [host rangeOfString:@"acs."].location != NSNotFound ||
        [host rangeOfString:@"acs4"].location != NSNotFound) {
        NSString *dec = [raw stringByRemovingPercentEncoding] ?: raw;
        return PRFindIdByPatterns(dec, @[@"\"itemNumId\"\\s*:\\s*\"?([0-9]{9,15})",
                                         @"\"itemId\"\\s*:\\s*\"?([0-9]{9,15})",
                                         @"\"item_id\"\\s*:\\s*\"?([0-9]{9,15})",
                                         @"\"auctionId\"\\s*:\\s*\"?([0-9]{9,15})",
                                         @"\"itemIdStr\"\\s*:\\s*\"([0-9]{9,15})"]);
    }
    return nil;
}
// 来源可信度：详情接口响应/商品页链接(2) > POST body/WebView(1) > 普通网络请求(0)
static int PRItemSourceRank(NSString *s) {
    if (!s) return 0;
    if ([s rangeOfString:@"详情接口"].location != NSNotFound ||
        [s rangeOfString:@"商品页"].location != NSNotFound ||
        [s rangeOfString:@"itemURL"].location != NSNotFound ||
        [s rangeOfString:@"openURL"].location != NSNotFound ||
        [s rangeOfString:@"页面ivar"].location != NSNotFound ||
        [s rangeOfString:@"分享"].location != NSNotFound ||
        [s rangeOfString:@"查券解析"].location != NSNotFound) return 2;
    if ([s rangeOfString:@"POST body"].location != NSNotFound ||
        [s rangeOfString:@"WebView"].location != NSNotFound) return 1;
    return 0;
}
static NSString *PRCapturedItemId = nil;
static NSString *PRCapturedProductURL = nil;   // 抓到的真实商品链接/口令（查券用）
static NSString *PRItemSource = @"无";
static NSString *PRManualItemId = nil;
static double PRManualPrice = 0;
static NSDate *PRManualDate = nil;
static double PRCapturedPrice = 0;
static NSString *PRPriceSource = @"无";
static BOOL PRPriceFromUI = NO;
static void PRAutoFetchPrice(NSString *itemId);
static void PRUpdateCouponBar(NSString *sku);
static void PRSetItemId(NSString *sid, NSString *source) {
    if (!PRIsValidItemId(sid)) return;
    // 防串ID：低可信来源（普通网络请求 URL）不能覆盖高可信来源（详情接口/商品页链接）
    if (PRIsValidItemId(PRCapturedItemId) && ![sid isEqualToString:PRCapturedItemId]) {
        int oldR = PRItemSourceRank(PRItemSource), newR = PRItemSourceRank(source);
        if (newR < oldR) {
            PRLog([NSString stringWithFormat:@"忽略低可信ID=%@ 来源=%@ (当前=%@ 来源=%@)", sid, source ?: @"", PRCapturedItemId, PRItemSource]);
            return;
        }
    }
    if (![sid isEqualToString:PRCapturedItemId]) {
        PRCapturedItemId = sid;
        PRItemSource = source ?: @"未知";
        // 换商品后旧价格作废，由新商品的自动查价填充
        PRCapturedPrice = 0; PRPriceSource = @"无"; PRPriceFromUI = NO;
        PRLog([NSString stringWithFormat:@"捕获商品ID=%@ 来源=%@", sid, PRItemSource]);
        // 拿到ID就自动查券/查价，并刷新页面上的优惠券横条
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PRAutoFetchPrice(sid);
            PRUpdateCouponBar(sid);
        });
    }
}

#pragma mark - 当前价自动捕获（页面UI文字 / 接口响应兜底）
static void PRSetPrice(double p, NSString *source) {
    if (p <= 0 || p > 10000000) return;
    BOOL isUI = [source hasPrefix:@"页面"] || [source hasPrefix:@"网页"];
    BOOL isCoupon = [source hasPrefix:@"券后价"] || [source hasPrefix:@"参考价"];
    if (!isUI && !isCoupon && PRPriceFromUI) return;
    if (isUI && !isCoupon) PRPriceFromUI = YES;
    if (fabs(p - PRCapturedPrice) > 0.004 || ![source isEqualToString:PRPriceSource]) {
        PRCapturedPrice = p;
        PRPriceSource = source ?: @"未知";
        PRLog([NSString stringWithFormat:@"捕获当前价=¥%.2f 来源=%@", p, PRPriceSource]);
    }
}

// 从带 ¥ 的文字里解析价格
static double PRParseYuan(NSString *s) {
    if (!s || s.length < 2 || s.length > 60) return 0;
    if ([s rangeOfString:@"¥"].location == NSNotFound &&
        [s rangeOfString:@"￥"].location == NSNotFound &&
        [s rangeOfString:@"元"].location == NSNotFound) return 0;
    NSArray *bad = @[@"月供", @"免息", @"运费", @"已售", @"人付款", @"人收货", @"定金", @"尾款", @"积分", @"红包"];
    for (NSString *b in bad) if ([s rangeOfString:b].location != NSNotFound) return 0;
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"[¥￥]\\s*([0-9]{1,7}(?:\\.[0-9]{1,2})?)" options:0 error:nil];
    });
    NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!m || m.numberOfRanges < 2) return 0;
    return [[s substringWithRange:[m rangeAtIndex:1]] doubleValue];
}

// 标签文字 -> 价格。淘宝常见「¥」与数字分开渲染，所以纯数字且字号>=16 也认
static double PRParsePriceText(NSString *s, double fontSize) {
    if (!s || s.length < 1 || s.length > 50) return 0;
    double p = PRParseYuan(s);
    if (p > 0) return p;
    if (fontSize < 16) return 0;
    NSString *t = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([t hasSuffix:@"起"]) t = [t substringToIndex:t.length - 1];
    if (t.length < 2 || t.length > 12) return 0;
    static NSRegularExpression *re2 = nil;
    static dispatch_once_t once2;
    dispatch_once(&once2, ^{
        re2 = [NSRegularExpression regularExpressionWithPattern:@"^[0-9]{1,7}(\\.[0-9]{1,2})?$" options:0 error:nil];
    });
    if (![re2 firstMatchInString:t options:0 range:NSMakeRange(0, t.length)]) return 0;
    return [t doubleValue];
}

static void PRCollectPriceTexts(UIView *v, NSMutableArray *out, int depth) {
    if (!v || depth > 14 || out.count > 400) return;
    if (v.hidden || v.alpha < 0.05) return;
    // 跳过插件自己的面板，别把自己显示的“当前价”当页面价
    if ([v isKindOfClass:NSClassFromString(@"PRPanelView")]) return;
    if ([NSStringFromClass([v class]) isEqualToString:@"PRCouponBar"]) return;
    if ([v isKindOfClass:[UILabel class]]) {
        UILabel *l = (UILabel *)v;
        if (l.text.length && l.text.length < 50) {
            [out addObject:@{@"t": l.text, @"f": @(l.font.pointSize)}];
        }
    } else if ([v respondsToSelector:NSSelectorFromString(@"text")]) {
        @try {
            id txt = [v valueForKey:@"text"];
            if ([txt isKindOfClass:[NSString class]] && [(NSString *)txt length] > 0 && [(NSString *)txt length] < 50) {
                double fs = 12;
                @try { id f = [v valueForKey:@"font"]; if (f && [f respondsToSelector:@selector(pointSize)]) fs = [(UIFont *)f pointSize]; } @catch (NSException *e) {}
                [out addObject:@{@"t": txt, @"f": @(fs)}];
            }
        } @catch (NSException *e) {}
    }
    for (UIView *sub in v.subviews) PRCollectPriceTexts(sub, out, depth + 1);
}

@protocol PRWKJS <NSObject>
- (void)evaluateJavaScript:(NSString *)js completionHandler:(void (^)(id, NSError *))handler;
@end

static void PRScanWebViews(UIView *v, int depth, NSString *tag) {
    if (!v || depth > 14) return;
    if ([v isKindOfClass:NSClassFromString(@"WKWebView")]) {
        NSString *js = @"(function(){try{return (document.body&&document.body.innerText)?document.body.innerText.substring(0,4000):'';}catch(e){return '';}})()";
        id<PRWKJS> wv = (id<PRWKJS>)v;
        [wv evaluateJavaScript:js completionHandler:^(id res, NSError *err) {
            if ([res isKindOfClass:[NSString class]] && [(NSString *)res length] > 0) {
                double p = PRParseYuan((NSString *)res);
                if (p > 0) PRSetPrice(p, [NSString stringWithFormat:@"网页文本(%@)", tag]);
            }
        }];
    }
    for (UIView *sub in v.subviews) PRScanWebViews(sub, depth + 1, tag);
}

static void PRScanControllerPrice(UIViewController *vc, NSString *tag) {
    if (!vc || ![vc isViewLoaded] || !vc.view) return;
    NSMutableArray *out = [NSMutableArray array];
    PRCollectPriceTexts(vc.view, out, 0);
    double best = 0, bestFont = 0;
    BOOL bestHasYuan = NO;
    NSString *bestText = nil;
    int shown = 0, candCount = 0;
    for (NSDictionary *d in out) {
        NSString *t = [d objectForKey:@"t"];
        double f = [[d objectForKey:@"f"] doubleValue];
        double p = PRParsePriceText(t, f);
        if (p <= 0) continue;
        candCount++;
        BOOL hasYuan = ([t rangeOfString:@"¥"].location != NSNotFound) || ([t rangeOfString:@"￥"].location != NSNotFound);
        if (shown < 12) {
            PRLog([NSString stringWithFormat:@"候选价[%@] ¥%.2f 字号%.0f 文=%@", tag, p, f, t]);
            shown++;
        }
        // 字号大优先；同字号带¥的优先
        if (best <= 0 || f > bestFont + 0.01 || (fabs(f - bestFont) <= 0.01 && hasYuan && !bestHasYuan)) {
            best = p; bestFont = f; bestHasYuan = hasYuan; bestText = t;
        }
    }
    if (best > 0) PRSetPrice(best, [NSString stringWithFormat:@"页面UI(%@·%@)", tag, bestText]);
    if (candCount > 0) {
        PRLog([NSString stringWithFormat:@"扫描[%@] 文本数=%lu 价格候选=%d 选中=¥%.2f", tag, (unsigned long)out.count, candCount, best]);
    } else {
        NSMutableArray *samples = [NSMutableArray array];
        for (NSUInteger i = 0; i < out.count && samples.count < 6; i++) {
            NSDictionary *d = [out objectAtIndex:i];
            [samples addObject:[NSString stringWithFormat:@"(%.0fpt)%@", [[d objectForKey:@"f"] doubleValue], [d objectForKey:@"t"]]];
        }
        PRLog([NSString stringWithFormat:@"扫描[%@] 文本数=%lu 无价格候选，样例: %@", tag, (unsigned long)out.count, [samples componentsJoinedByString:@" | "]]);
    }
    PRScanWebViews(vc.view, 0, tag);
}

// 网络响应里抓 itemId（详情接口响应体兜底）
static void PRScanResponseForItemId(NSData *data, NSURL *url) {
    if (!data || data.length == 0 || data.length > 4000000) return;
    NSString *u = (url.absoluteString ?: @"").lowercaseString;
    NSString *host = (url.host ?: @"").lowercaseString;
    if ([host rangeOfString:@"qlnode"].location != NSNotFound) return;
    if ([host rangeOfString:@"workbuddy"].location != NSNotFound) return;
    // 只认明确的商品详情接口，避免推荐流/埋点响应里的别的 itemId 串进来
    BOOL detailApi = ([u rangeOfString:@"detail.getdetail"].location != NSNotFound) ||
                     ([u rangeOfString:@"pcdetail"].location != NSNotFound) ||
                     ([u rangeOfString:@"item.get"].location != NSNotFound) ||
                     ([u rangeOfString:@"/detail"].location != NSNotFound && [u rangeOfString:@"item"].location != NSNotFound);
    if (!detailApi) return;
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!body || body.length > 3000000) return;
    // itemNumId 优先（主商品ID），其次 itemIdStr / itemId / item_id / auctionId
    NSString *sid = PRFindIdByPatterns(body, @[@"\"itemNumId\"\\s*:\\s*\"?([0-9]{9,15})",
                                               @"\"itemIdStr\"\\s*:\\s*\"([0-9]{9,15})",
                                               @"\"itemId\"\\s*:\\s*\"?([0-9]{9,15})",
                                               @"\"item_id\"\\s*:\\s*\"?([0-9]{9,15})",
                                               @"\"auctionId\"\\s*:\\s*\"?([0-9]{9,15})"]);
    if (sid) {
        dispatch_async(dispatch_get_main_queue(), ^{ PRSetItemId(sid, @"详情接口响应"); });
    }
    return;
}

// 网络响应里价格字段（仅作兜底，界面文字优先）
static void PRScanResponseForPrice(NSData *data, NSURL *url) {
    if (!data || data.length == 0 || data.length > 3000000) return;
    NSString *host = url.host ?: @"";
    if ([host rangeOfString:@"workbuddy"].location != NSNotFound) return;
    if ([host rangeOfString:@"qlnode"].location != NSNotFound) return;
    static int scanCount = 0;
    if (scanCount > 40) return;
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!s || s.length < 10) return;
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"\"(priceText|priceShow|price|salePrice|promotionPrice|nowPrice|currentPrice|originalPrice|reservePrice)\"\\s*:\\s*\"?([¥￥]?[0-9]{1,7}(?:\\.[0-9]{1,2})?)\"?" options:0 error:nil];
    });
    NSArray *ms = [re matchesInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!ms.count) return;
    scanCount++;
    int shown = 0;
    for (NSTextCheckingResult *m in ms) {
        if (m.numberOfRanges < 3) continue;
        NSString *field = [s substringWithRange:[m rangeAtIndex:1]];
        NSString *val = [s substringWithRange:[m rangeAtIndex:2]];
        NSCharacterSet *sym = [NSCharacterSet characterSetWithCharactersInString:@"¥￥"];
        double p = [[val stringByTrimmingCharactersInSet:sym] doubleValue];
        if (p <= 0) continue;
        if (shown < 6) {
            PRLog([NSString stringWithFormat:@"接口价字段 %@=%@ (%@)", field, val, url.lastPathComponent ?: @""]);
            shown++;
        }
        if ([field isEqualToString:@"priceText"] || [field isEqualToString:@"priceShow"]) {
            PRSetPrice(p, [NSString stringWithFormat:@"接口:%@", field]);
        }
    }
}

#pragma mark - 云端价格 API（自己的库，platform=taobao）
typedef void (^PRHistoryCB)(NSArray<NSDictionary *> *points);
static void PRUploadPrice(NSString *sku, double price) {
    static NSString *lastSku = nil;
    static double lastPrice = 0;
    static NSDate *lastTime = nil;
    if (sku && [sku isEqualToString:lastSku] && fabs(price - lastPrice) < 0.004 &&
        lastTime && [[NSDate date] timeIntervalSinceDate:lastTime] < 1800) {
        PRLog([NSString stringWithFormat:@"跳过重复上传 sku=%@ price=%.2f", sku, price]);
        return;
    }
    lastSku = sku; lastPrice = price; lastTime = [NSDate date];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:@"%@/.cloud/database/rest/price_history", PRCloudEndpoint]]];
    req.HTTPMethod = @"POST";
    [req setValue:PRCloudKey forHTTPHeaderField:@"x-wb-webapp-access-key"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"return=minimal" forHTTPHeaderField:@"Prefer"];
    NSDictionary *body = @{@"sku": sku ?: @"unknown", @"price": @(price),
                           @"platform": PRPlatform, @"device_id": @"trollstore-taobao"};
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        PRLog([NSString stringWithFormat:@"上传价 sku=%@ price=%.2f HTTP=%ld err=%@",
               sku, price, (long)[(NSHTTPURLResponse *)resp statusCode], err.localizedDescription ?: @"none"]);
    }];
    [task resume];
}
static void PRFetchHistory(NSString *sku, PRHistoryCB cb) {
    NSString *encoded = [sku stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"";
    NSString *url = [NSString stringWithFormat:
        @"%@/.cloud/database/rest/price_history?select=price,created_at&sku=eq.%@&platform=eq.%@&order=created_at.asc&limit=1000",
        PRCloudEndpoint, encoded, PRPlatform];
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

#pragma mark - 免密钥查券 API（qlnode MCP，JSON-RPC over SSE）
typedef void (^PRCouponCB)(NSDictionary *info, NSString *message);
// 解析 MCP 的 SSE 响应：找到 "data:" 行 -> JSON -> result.structuredContent
static NSDictionary *PRParseMCPResponse(NSData *data) {
    if (!data) return nil;
    NSString *txt = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!txt) return nil;
    NSString *jsonLine = nil;
    for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
        NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([t hasPrefix:@"data:"]) { jsonLine = [t substringFromIndex:5]; break; }
    }
    if (!jsonLine) jsonLine = txt;
    id root = [NSJSONSerialization JSONObjectWithData:[jsonLine dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![root isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *result = [root objectForKey:@"result"];
    if (![result isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *sc = [result objectForKey:@"structuredContent"];
    if ([sc isKindOfClass:[NSDictionary class]]) return sc;
    // 兜底：content[0].text 里可能再嵌一层 JSON
    NSArray *content = [result objectForKey:@"content"];
    if ([content isKindOfClass:[NSArray class]] && content.count) {
        NSString *ct = [[content objectAtIndex:0] objectForKey:@"text"];
        if (ct) {
            id inner = [NSJSONSerialization JSONObjectWithData:[ct dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if ([inner isKindOfClass:[NSDictionary class]]) return inner;
        }
    }
    return nil;
}
static void PRQueryCoupon(NSString *productURL, PRCouponCB cb) {
    if (!productURL || !productURL.length) {
        if (cb) cb(nil, @"没有可用的商品链接");
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:PRCouponEndpoint]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"application/json, text/event-stream" forHTTPHeaderField:@"Accept"];
    req.timeoutInterval = 30;
    NSDictionary *payload = @{
        @"jsonrpc": @"2.0", @"id": @1, @"method": @"tools/call",
        @"params": @{ @"name": @"query_product_coupon",
                      @"arguments": @{ @"content": productURL } }
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *info = PRParseMCPResponse(data);
        NSString *msg = nil;
        if (info) {
            msg = [info objectForKey:@"message"];
        } else if (err) {
            msg = err.localizedDescription;
        } else {
            msg = [NSString stringWithFormat:@"查券失败 HTTP=%ld", (long)[(NSHTTPURLResponse *)resp statusCode]];
        }
        PRLog([NSString stringWithFormat:@"查券 url=%@ 有券=%@ 券后价=%@ msg=%@",
               productURL, [info objectForKey:@"has_coupon"], [info objectForKey:@"final_price"], msg]);
        dispatch_async(dispatch_get_main_queue(), ^{ if (cb) cb(info, msg); });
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
        [all writeToFile:PRLocalPricesPath() atomically:YES];
    } @catch (NSException *e) { PRLog(@"本地保存失败"); }
}
static double PRCachedPriceForSKU(NSString *sku) {
    if (!PRIsValidItemId(sku)) return 0;
    NSDictionary *all = [NSDictionary dictionaryWithContentsOfFile:PRLocalPricesPath()];
    NSArray *arr = [all objectForKey:sku];
    if (![arr isKindOfClass:[NSArray class]] || arr.count==0) return 0;
    double p = [[[arr lastObject] objectForKey:@"p"] doubleValue];
    return (p>0 && p<1000000) ? p : 0;
}

#pragma mark - 商品页优惠券横条（自动显示，一点领券）
static NSMutableDictionary *PRCouponCache = nil;
static __weak UIViewController *PRCurrentDetailVC = nil;

@interface PRCouponBar : UIView
@property (nonatomic, copy) NSString *sku;
@property (nonatomic, strong) NSDictionary *info;
@property (nonatomic, strong) UILabel *lab;
- (instancetype)initWithInfo:(NSDictionary *)info sku:(NSString *)sku;
@end
@implementation PRCouponBar
- (instancetype)initWithInfo:(NSDictionary *)info sku:(NSString *)sku {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _info = info; _sku = sku;
        self.backgroundColor = [UIColor colorWithRed:1.0 green:0.28 blue:0.0 alpha:0.97];
        self.layer.cornerRadius = 12;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.28; self.layer.shadowRadius = 6; self.layer.shadowOffset = CGSizeMake(0, 2);
        _lab = [[UILabel alloc] initWithFrame:CGRectZero];
        _lab.textColor = [UIColor whiteColor];
        _lab.font = [UIFont boldSystemFontOfSize:15];
        _lab.textAlignment = NSTextAlignmentCenter;
        _lab.adjustsFontSizeToFitWidth = YES;
        _lab.minimumScaleFactor = 0.65;
        _lab.numberOfLines = 1;
        [self addSubview:_lab];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTap)];
        [self addGestureRecognizer:tap];
        [self refresh];
    }
    return self;
}
- (void)refresh {
    BOOL has = [[_info objectForKey:@"has_coupon"] boolValue];
    if (!has) { self.hidden = YES; return; }
    self.hidden = NO;
    NSString *amount = [NSString stringWithFormat:@"%@", [_info objectForKey:@"coupon_amount"] ?: @"0"];
    NSString *finalP = [NSString stringWithFormat:@"%@", [_info objectForKey:@"final_price"] ?: @"--"];
    _lab.text = [NSString stringWithFormat:@"🎟 隐藏券 %@元 ｜ 券后¥%@ ｜ 点我领券 ›", amount, finalP];
    PRLog([NSString stringWithFormat:@"展示优惠券横条 sku=%@ %@", _sku ?: @"", _lab.text]);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _lab.frame = CGRectInset(self.bounds, 12, 0);
}
- (void)onTap {
    static NSDate *lastTap = nil;
    if (lastTap && [[NSDate date] timeIntervalSinceDate:lastTap] < 1.5) return;
    lastTap = [NSDate date];
    id ct = [_info objectForKey:@"copy_text"];
    NSString *copyText = [ct isKindOfClass:[NSString class]] ? (NSString *)ct : @"";
    if (!copyText.length) {
        id pu = [_info objectForKey:@"promotion_url"];
        if ([pu isKindOfClass:[NSString class]]) copyText = (NSString *)pu;
    }
    if (!copyText.length) return;
    [UIPasteboard generalPasteboard].string = copyText;
    PRLog(@"点击优惠券横条：已复制淘口令，回淘宝首页领券");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSURL *tb = [NSURL URLWithString:@"taobao://"];
        if ([[UIApplication sharedApplication] respondsToSelector:@selector(openURL:options:completionHandler:)]) {
            [[UIApplication sharedApplication] openURL:tb options:@{} completionHandler:nil];
        } else {
            [[UIApplication sharedApplication] openURL:tb];
        }
    });
}
@end

static void PRUpdateCouponBar(NSString *sku) {
    if (!PRIsValidItemId(sku)) return;
    UIViewController *vc = PRCurrentDetailVC;
    if (!vc || ![vc isViewLoaded] || !vc.view) return;
    if (![PRCapturedItemId isEqualToString:sku]) return; // 当前页已切到别的商品
    PRCouponBar *bar = nil;
    for (UIView *v in vc.view.subviews) if ([v isKindOfClass:[PRCouponBar class]]) { bar = (PRCouponBar *)v; break; }
    NSDictionary *info = [PRCouponCache objectForKey:sku];
    BOOL has = [[info objectForKey:@"has_coupon"] boolValue];
    if (!has) { if (bar) [bar removeFromSuperview]; return; }
    if (bar && ![bar.sku isEqualToString:sku]) { [bar removeFromSuperview]; bar = nil; }
    if (!bar) {
        bar = [[PRCouponBar alloc] initWithInfo:info sku:sku];
        [vc.view addSubview:bar];
    } else {
        bar.info = info; [bar refresh];
    }
    CGFloat w = vc.view.bounds.size.width - 20;
    CGFloat h = 46;
    CGFloat safeBottom = 0;
    if (@available(iOS 11.0, *)) safeBottom = vc.view.safeAreaInsets.bottom;
    bar.frame = CGRectMake(10, vc.view.bounds.size.height - 100 - safeBottom - h - 4, w, h);
}

#pragma mark - 自动查价（按商品ID查券后价/参考价，无弹窗，自动记到自己的云端）
static NSString *PRLastAutoSku = nil;
static NSDate *PRLastAutoTime = nil;
static void PRAutoFetchPrice(NSString *itemId) {
    if (!PRIsValidItemId(itemId)) return;
    if ([PRLastAutoSku isEqualToString:itemId] && PRLastAutoTime && [[NSDate date] timeIntervalSinceDate:PRLastAutoTime] < 60) return;
    PRLastAutoSku = itemId; PRLastAutoTime = [NSDate date];
    NSString *q = [NSString stringWithFormat:@"https://item.taobao.com/item.htm?id=%@", itemId];
    PRQueryCoupon(q, ^(NSDictionary *info, NSString *message) {
        double fp = [[info objectForKey:@"final_price"] doubleValue];
        PRLog([NSString stringWithFormat:@"自动查价 sku=%@ 有券=%@ 券后价=%.2f msg=%@", itemId, [info objectForKey:@"has_coupon"], fp, message ?: @""]);
        if (info) {
            if (!PRCouponCache) PRCouponCache = [NSMutableDictionary dictionary];
            [PRCouponCache setObject:info forKey:itemId];
            PRUpdateCouponBar(itemId);
        }
        if (fp > 0) {
            PRSetPrice(fp, @"券后价(自动)");
            if ([PRCapturedItemId isEqualToString:itemId]) {
                PRUploadPrice(itemId, fp);
                PRSaveLocalPrice(itemId, fp);
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:@"PRPriceUpdated" object:nil];
        }
    });
}

#pragma mark - VC ivar 深度递归抓商品ID
static NSString *PRDeepFindItemId(id obj, NSMutableSet *visited, int depth) {
    if (!obj || depth > 6 || [visited containsObject:obj]) return nil;
    [visited addObject:obj];
    NSString *found = nil;
    // 字符串直接解析
    if ([obj isKindOfClass:[NSString class]]) {
        return PRExtractItemId((NSString *)obj);
    }
    if ([obj isKindOfClass:[NSNumber class]]) {
        NSString *s = [(NSNumber *)obj stringValue];
        return PRIsValidItemId(s) ? s : nil;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        for (id e in (NSArray *)obj) { found = PRDeepFindItemId(e, visited, depth+1); if (found) return found; }
        return nil;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        for (id key in (NSDictionary *)obj) {
            found = PRDeepFindItemId(key, visited, depth+1); if (found) return found;
            found = PRDeepFindItemId([(NSDictionary *)obj objectForKey:key], visited, depth+1); if (found) return found;
        }
        return nil;
    }
    // 递归 ivar
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([obj class], &count);
    for (unsigned int i=0;i<count;i++) {
        const char *name = ivar_getName(ivars[i]);
        NSString *sName = [NSString stringWithUTF8String:name];
        if ([sName rangeOfString:@"item"].location != NSNotFound ||
            [sName rangeOfString:@"goods"].location != NSNotFound ||
            [sName rangeOfString:@"Id"].location != NSNotFound ||
            [sName rangeOfString:@"ID"].location != NSNotFound) {
            @try {
                id val = object_getIvar(obj, ivars[i]);
                found = PRDeepFindItemId(val, visited, depth+1);
                if (found) { free(ivars); return found; }
            } @catch (NSException *e) {}
        }
    }
    free(ivars);
    return nil;
}

#pragma mark - 面板
// 前向声明（这两个函数定义在文件后半段，面板代码先用到）
static BOOL PRIsRealShareLink(NSString *s);
@interface PRPanelView : UIView <UITableViewDataSource, UITableViewDelegate>
- (instancetype)initWithItemId:(NSString *)sid price:(double)price host:(UIViewController *)host;
@end

@implementation PRPanelView {
    NSString *_sku;
    double _price;
    UIViewController *_hostVC;
    UITableView *_menu;
    UILabel *_info;
    NSArray<NSString *> *_items;
    id _priceObs;
}
- (instancetype)initWithItemId:(NSString *)sid price:(double)price host:(UIViewController *)host {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _sku = sid; _price = price; _hostVC = host;
        double cached = PRCachedPriceForSKU(sid);
        if (_price <= 0 && cached > 0) _price = cached;
        if (_price <= 0 && PRManualDate && [[NSDate date] timeIntervalSinceDate:PRManualDate] < 600) _price = PRManualPrice;
        _items = @[@"一键查券(领券+券后价)", @"记录当前价到云端", @"查看历史最低价", @"算最优到手价", @"手动设置 商品ID / 价格", @"导出诊断日志"];
        [self setupUI];
        PRLog([NSString stringWithFormat:@"面板打开 itemId=%@ 来源=%@ price=%.2f", _sku ?: @"未识别", PRItemSource, _price]);
    }
    return self;
}
- (void)setupUI {
    self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.96];
    self.layer.cornerRadius = 14;
    self.clipsToBounds = YES;
    CGFloat w = 300, h = 420;
    self.frame = CGRectMake(0, 0, w, h);
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, w-24, 26)];
    title.text = @"淘宝比价助手 TaoPriceRadar";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:14];
    [self addSubview:title];
    _info = [[UILabel alloc] initWithFrame:CGRectMake(12, 36, w-24, 40)];
    _info.textColor = [UIColor colorWithRed:1.0 green:0.8 blue:0.4 alpha:1];
    _info.font = [UIFont systemFontOfSize:12];
    _info.numberOfLines = 2;
    [self addSubview:_info];
    [self refreshInfo];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"✕" forState:UIControlStateNormal];
    close.frame = CGRectMake(w-34, 6, 28, 28);
    [close addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:close];
    _menu = [[UITableView alloc] initWithFrame:CGRectMake(0, 80, w, h-84) style:UITableViewStylePlain];
    _menu.backgroundColor = [UIColor clearColor];
    _menu.separatorColor = [UIColor colorWithWhite:1 alpha:0.12];
    _menu.dataSource = self; _menu.delegate = self;
    [_menu registerClass:[UITableViewCell class] forCellReuseIdentifier:@"cell"];
    [self addSubview:_menu];
    __weak PRPanelView *ws = self;
    _priceObs = [[NSNotificationCenter defaultCenter] addObserverForName:@"PRPriceUpdated" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        [ws syncFromGlobal];
    }];
}
- (void)syncFromGlobal {
    if (PRIsValidItemId(PRCapturedItemId)) _sku = PRCapturedItemId;
    if (PRCapturedPrice > 0) _price = PRCapturedPrice;
    [self refreshInfo];
}
- (void)refreshInfo {
    if (_price <= 0)
        _info.text = [NSString stringWithFormat:@"商品ID:%@ 来源:%@\n价格未抓到，点「手动设置」填一次", _sku ?: @"未识别", PRItemSource];
    else
        _info.text = [NSString stringWithFormat:@"商品ID:%@ 来源:%@\n当前价:¥%.2f (%@)", _sku ?: @"未识别", PRItemSource, _price, PRPriceSource];
}
- (void)setSku:(NSString *)sku price:(double)p {
    _sku = sku; _price = p; PRCapturedItemId = sku; PRItemSource = @"手动"; PRPriceSource = @"手动";
    [self refreshInfo];
}
- (void)close {
    if (_priceObs) { [[NSNotificationCenter defaultCenter] removeObserver:_priceObs]; _priceObs = nil; }
    [self removeFromSuperview];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return _items.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [t dequeueReusableCellWithIdentifier:@"cell" forIndexPath:ip];
    c.textLabel.text = [_items objectAtIndex:ip.row];
    c.textLabel.textColor = [UIColor whiteColor];
    c.backgroundColor = [UIColor clearColor];
    return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [t deselectRowAtIndexPath:ip animated:YES];
    switch (ip.row) {
        case 0: [self actionCoupon]; break;
        case 1: [self actionRecord]; break;
        case 2: [self actionHistory]; break;
        case 3: [self actionBestPrice]; break;
        case 4: [self actionManual]; break;
        case 5: [self actionDiagnostics]; break;
    }
}
// 一键查券：自动问第三方免密钥接口，拿券 + 券后价 + 领券链接
- (void)actionCoupon {
    // 全自动查券：直接用已捕获的商品ID；不走剪贴板/不要求复制分享链接
    NSString *sid = PRIsValidItemId(_sku) ? _sku : (PRIsValidItemId(PRCapturedItemId) ? PRCapturedItemId : nil);
    if (!PRIsValidItemId(sid)) {
        [self alert:@"未识别商品" msg:@"还没抓到商品ID。请关掉面板、重新进一次商品详情页（等1~2秒）再点小猫。"];
        return;
    }
    NSString *share = PRIsRealShareLink(PRCapturedProductURL) ? PRCapturedProductURL : nil;
    __weak typeof(self) weak = self;
    void (^run)(NSString *) = ^(NSString *itemId) {
        PRPanelView *me = weak;
        if (!me) return;
        if (PRIsValidItemId(itemId)) {
            me->_sku = itemId;
            if (![PRCapturedItemId isEqualToString:itemId]) PRSetItemId(itemId, @"查券解析");
            [me refreshInfo];
        }
        NSString *q = nil;
        if (PRIsRealShareLink(share)) q = share;
        else if (PRIsValidItemId(itemId)) q = [NSString stringWithFormat:@"https://item.taobao.com/item.htm?id=%@", itemId];
        if (!q) { [me alert:@"未识别商品" msg:@"没解析出商品ID，请重新复制分享链接再试。"]; return; }
        PRLog([NSString stringWithFormat:@"开始查券 q=%@", q.length > 100 ? [q substringToIndex:100] : q]);
        PRQueryCoupon(q, ^(NSDictionary *info, NSString *message) {
            PRPanelView *strong = weak;
            if (!strong) return;
            if (!info) { [strong alert:@"查券失败" msg:message ?: @"接口返回异常"]; return; }
            NSString *cacheSku = PRIsValidItemId(strong->_sku) ? strong->_sku : PRCapturedItemId;
            if (PRIsValidItemId(cacheSku)) {
                if (!PRCouponCache) PRCouponCache = [NSMutableDictionary dictionary];
                [PRCouponCache setObject:info forKey:cacheSku];
                PRUpdateCouponBar(cacheSku);
            }
            BOOL has = [[info objectForKey:@"has_coupon"] boolValue];
            NSString *finalP = [info objectForKey:@"final_price"] ?: @"";
            NSString *title = [info objectForKey:@"title"] ?: @"";
            NSString *amount = [info objectForKey:@"coupon_amount"] ?: @"0";
            NSString *cond = [info objectForKey:@"coupon_condition"] ?: @"";
            double fp = [finalP doubleValue];
            if (fp > 0) {
                strong->_price = fp;
                PRSetPrice(fp, has ? @"券后价" : @"参考价");
                NSString *recordSku = PRIsValidItemId(strong->_sku) ? strong->_sku : PRCapturedItemId;
                if (PRIsValidItemId(recordSku)) { PRUploadPrice(recordSku, fp); PRSaveLocalPrice(recordSku, fp); }
                [strong refreshInfo];
            }
            NSString *detail;
            if (has) detail = [NSString stringWithFormat:@"%@\n券:%@元 (%@)\n券后价:¥%@", title, amount, cond, finalP];
            else if (fp > 0) detail = [NSString stringWithFormat:@"%@\n该商品暂无隐藏券。\n参考到手价:¥%.2f", title, fp];
            else detail = [NSString stringWithFormat:@"%@\n暂无隐藏券，接口也没给出参考价。", message ?: @""];
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:(has ? @"查到券了" : @"暂无隐藏券") message:detail preferredStyle:UIAlertControllerStyleAlert];
            if (has) {
                [ac addAction:[UIAlertAction actionWithTitle:@"一键领券下单(淘口令)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    NSString *copyText = [info objectForKey:@"copy_text"];
                    NSString *purl = [info objectForKey:@"promotion_url"];
                    if (!copyText.length) copyText = purl ?: @"";
                    if (!copyText.length) return;
                    [UIPasteboard generalPasteboard].string = copyText;
                    PRLog(@"一键领券：已复制淘口令，直接回淘宝首页");
                    // 不弹中间提示框（弹窗叠加会把领券流程卡住），稍等系统收起当前弹窗后直接回淘宝首页
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSURL *tb = [NSURL URLWithString:@"taobao://"];
                        if ([[UIApplication sharedApplication] respondsToSelector:@selector(openURL:options:completionHandler:)]) {
                            [[UIApplication sharedApplication] openURL:tb options:@{} completionHandler:nil];
                        } else {
                            [[UIApplication sharedApplication] openURL:tb];
                        }
                    });
                }]];
            }
            [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
            UIViewController *top = [strong topVC];
            if (top) [top presentViewController:ac animated:YES completion:nil];
        });
    };
    run(sid);
}
- (void)actionRecord {
    if (!PRIsValidItemId(_sku) && PRIsValidItemId(PRCapturedItemId)) _sku = PRCapturedItemId;
    if (!PRIsValidItemId(_sku)) { [self alert:@"商品ID未识别" msg:@"请点「一键查券」自动解析，或手动设置商品ID，再记录。"]; return; }
    if (_price <= 0 && PRCapturedPrice > 0) { _price = PRCapturedPrice; [self refreshInfo]; }
    if (_price <= 0 && _hostVC) {
        PRScanControllerPrice(_hostVC, @"记录前");
        if (PRCapturedPrice > 0) { _price = PRCapturedPrice; [self refreshInfo]; }
    }
    if (_price <= 0) { [self alert:@"价格为空" msg:@"页面没扫描到价格，请先手动设置价格，再记录。"]; return; }
    PRUploadPrice(_sku, _price);
    PRSaveLocalPrice(_sku, _price);
    [self alert:@"已记录" msg:[NSString stringWithFormat:@"商品ID %@ 价格 ¥%.2f 已上传到你的云端。\n不同时段多记几次，历史最低才准。", _sku, _price]];
}
- (void)actionHistory {
    if (!PRIsValidItemId(_sku) && PRIsValidItemId(PRCapturedItemId)) _sku = PRCapturedItemId;
    if (!PRIsValidItemId(_sku)) { [self alert:@"商品ID未识别" msg:@"先点「一键查券」自动解析商品ID，或手动设置。"]; return; }
    __weak typeof(self) weak = self;
    PRFetchHistory(_sku, ^(NSArray<NSDictionary *> *points) {
        if (!points.count) {
            [weak alert:@"暂无历史" msg:@"这个商品还没有价格记录。先「记录当前价」，累积几次后就有历史最低了。"];
            return;
        }
        double minP = DBL_MAX, maxP = 0, sum = 0;
        for (NSDictionary *r in points) {
            double p = [[r objectForKey:@"price"] doubleValue];
            if (p>0 && p<1000000) { minP = MIN(minP,p); maxP = MAX(maxP,p); sum += p; }
        }
        double avg = sum/points.count;
        NSString *msg = [NSString stringWithFormat:@"共 %lu 条记录\n最低:¥%.2f  最高:¥%.2f  平均:¥%.2f\n当前:¥%.2f",
            (unsigned long)points.count, minP==DBL_MAX?0:minP, maxP, avg, _price];
        [weak alert:@"历史价" msg:msg];
    });
}
- (void)actionBestPrice {
    if (!PRIsValidItemId(_sku) && PRIsValidItemId(PRCapturedItemId)) _sku = PRCapturedItemId;
    if (!PRIsValidItemId(_sku)) { [self alert:@"商品ID未识别" msg:@"先点「一键查券」自动解析商品ID，或手动设置。"]; return; }
    if (_price <= 0 && PRCapturedPrice > 0) _price = PRCapturedPrice;
    __weak typeof(self) weak = self;
    PRFetchHistory(_sku, ^(NSArray<NSDictionary *> *points) {
        double minP = DBL_MAX;
        for (NSDictionary *r in points) {
            double p = [[r objectForKey:@"price"] doubleValue];
            if (p>0 && p<1000000) minP = MIN(minP,p);
        }
        double ref = minP==DBL_MAX ? _price : minP;
        NSString *verdict;
        if (_price<=0) verdict = @"当前价未知，请先设置价格。";
        else if (minP==DBL_MAX) verdict = @"暂无历史数据，先记录几次价格再判断。";
        else if (_price <= minP*1.02) verdict = [NSString stringWithFormat:@"当前价已接近历史最低(¥%.2f)，可以入手。", minP];
        else verdict = [NSString stringWithFormat:@"历史最低¥%.2f，当前高约%.0f%%，建议再等等或用券。", minP, (ref>0?(_price-ref)/ref*100:0)];
        [weak alert:@"最优购买建议" msg:verdict];
    });
}
- (void)actionManual {
    __weak typeof(self) weak = self;
    [self prompt:@"商品ID" placeholder:@"淘宝商品ID(9-15位数字)" def:_sku ?: @"" handler:^(NSString *sid) {
        NSString *clean = [sid stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!PRIsValidItemId(clean)) {
            [weak alert:@"商品ID格式不对" msg:@"应为 9-15 位纯数字，可从商品链接 item.htm?id= 后面复制。"];
            return;
        }
        [weak prompt:@"当前价格" placeholder:@"如 49.90" def:@"" handler:^(NSString *ps) {
            double pr = [ps doubleValue];
            [weak prompt:@"确认价格" placeholder:@"" def:[NSString stringWithFormat:@"%.2f", pr] handler:^(NSString *confirm) {
                PRManualItemId = clean; PRManualPrice = [confirm doubleValue]; PRManualDate = [NSDate date];
                PRSaveLocalPrice(clean, PRManualPrice);
                [weak setSku:clean price:PRManualPrice];
                [weak alert:@"已保存" msg:[NSString stringWithFormat:@"商品ID %@ 价格 ¥%.2f 已记住，下次打开自动带出。", clean, PRManualPrice]];
            }];
        }];
    }];
}
- (void)actionDiagnostics {
    NSString *log = PRAllLogs();
    if (log.length > 900) log = [log substringFromIndex:log.length-900];
    [self alert:@"诊断日志" msg:log];
}
- (void)prompt:(NSString *)title placeholder:(NSString *)ph def:(NSString *)def handler:(void(^)(NSString *))handler {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = ph; tf.text = def; tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        handler(ac.textFields.firstObject.text ?: @"");
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *top = [self topVC];
    if (top) [top presentViewController:ac animated:YES completion:nil];
}
- (void)alert:(NSString *)title msg:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController *top = [self topVC];
    if (top) [top presentViewController:ac animated:YES completion:nil];
}
- (UIViewController *)topVC {
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    UIViewController *top = w.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    return top;
}
@end

#pragma mark - 悬浮按钮（小猫，可拖动）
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
        [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(c) forKey:@"TBPRFloatCenter"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ PRFloatDidDrag = NO; });
    }
}
@end

static void PRShowPanel(UIViewController *vc) {
    for (UIView *v in vc.view.subviews) if ([v isKindOfClass:[PRPanelView class]]) { [v removeFromSuperview]; break; }
    PRPanelView *panel = [[PRPanelView alloc] initWithItemId:PRCapturedItemId price:PRCapturedPrice host:vc];
    CGSize ps = panel.frame.size;
    panel.center = CGPointMake(vc.view.bounds.size.width/2, vc.view.bounds.size.height/2);
    panel.frame = CGRectMake(vc.view.bounds.size.width-ps.width-10, vc.view.bounds.size.height-ps.height-70, ps.width, ps.height);
    [vc.view addSubview:panel];
    __weak PRPanelView *wp = panel;
    for (NSNumber *d in @[@1.2, @2.5, @4.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [wp syncFromGlobal];
        });
    }
}

static void PR_onFloatTap(id self, SEL _cmd) {
    if (PRFloatDidDrag) { PRFloatDidDrag = NO; return; }
    PRScanControllerPrice((UIViewController *)self, @"点击");
    PRShowPanel((UIViewController *)self);
}

#pragma mark - hook TBXDetailViewController 注入悬浮按钮
static void (*orig_viewDidAppear)(id, SEL, BOOL) = NULL;
static void PR_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_viewDidAppear) orig_viewDidAppear(self, _cmd, animated);
    UIViewController *vc = (UIViewController *)self;
    PRCurrentDetailVC = vc;
    // ivar 深度兜底抓商品ID
    if (!PRIsValidItemId(PRCapturedItemId)) {
        NSString *found = PRDeepFindItemId(vc, [NSMutableSet set], 0);
        if (found) PRSetItemId(found, @"页面ivar");
    }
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
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"TBPRFloatCenter"];
    CGPoint c = saved ? CGPointFromString(saved) : CGPointMake(vc.view.bounds.size.width - size/2 - 12, vc.view.bounds.size.height - size/2 - 80);
    if (c.x < size/2 || c.x > vc.view.bounds.size.width - size/2) c.x = vc.view.bounds.size.width - size/2 - 12;
    if (c.y < size/2+60 || c.y > vc.view.bounds.size.height - size/2 - 60) c.y = vc.view.bounds.size.height - size/2 - 80;
    btn.bounds = CGRectMake(0, 0, size, size);
    btn.center = c;
    PRLog([NSString stringWithFormat:@"商品页显示 itemId=%@", PRCapturedItemId ?: @"未识别"]);
    // 全自动：只要拿到商品ID就自动查券/查价，有券直接显示横条（不需要复制任何链接）
    if (PRIsValidItemId(PRCapturedItemId)) {
        NSString *known = PRCapturedItemId;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PRAutoFetchPrice(known);
            PRUpdateCouponBar(known);
        });
    }
    // 已缓存的券立即显示；并延迟再刷一次，等页面布局/安全区就绪
    for (NSNumber *d in @[@0.3, @1.2, @2.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PRUpdateCouponBar(PRCapturedItemId);
        });
    }
    // 多点延迟扫描页面文字抓当前价（页面有动画/异步渲染，扫早了可能没价）
    for (NSNumber *d in @[@0.6, @1.8, @3.2, @5.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PRScanControllerPrice(vc, [NSString stringWithFormat:@"%.1fs", d.doubleValue]);
        });
    }
}

#pragma mark - hook URL scheme / 网络请求抓商品ID
typedef void (^PRNetCB)(NSData *, NSURLResponse *, NSError *);
static BOOL PRIsRealShareLink(NSString *s) {
    if (!s || s.length < 6) return NO;
    // 查券接口只认真实分享短链/淘口令，不认 item.htm?id= 拼装链接
    if ([s rangeOfString:@"m.tb.cn"].location != NSNotFound) return YES;
    if ([s rangeOfString:@"tb.cn"].location != NSNotFound) return YES;
    if ([s rangeOfString:@"￥"].location != NSNotFound) return YES;
    if ([s rangeOfString:@"€"].location != NSNotFound) return YES;
    if ([s rangeOfString:@"₤"].location != NSNotFound) return YES;
    return NO;
}
static void PRParseItemIdFromURL(NSURL *url, NSString *source) {
    if (!url) return;
    NSString *s = url.absoluteString;
    NSString *found = PRItemIdFromURLStrict(url);
    if (found) PRSetItemId(found, source);
    // 只保存真实分享短链（查券接口要吃真实链接/口令，不认拼装链接）
    BOOL isProduct = ([s rangeOfString:@"m.tb.cn"].location != NSNotFound) ||
                     ([s rangeOfString:@"tb.cn"].location != NSNotFound);
    BOOL isAPI = ([s rangeOfString:@"mtop"].location != NSNotFound) ||
                 ([s rangeOfString:@"/api/"].location != NSNotFound) ||
                 ([s rangeOfString:@"h5api"].location != NSNotFound);
    if (isProduct && !isAPI && s.length < 500) {
        PRCapturedProductURL = s;
        PRLog([NSString stringWithFormat:@"捕获分享链接 来源=%@ url=%@", source, [s substringToIndex:MIN((NSUInteger)120, s.length)]]);
    }
}
static BOOL (*orig_openURL_opts)(id, SEL, NSURL *, NSDictionary *, id) = NULL;
static BOOL PR_openURL_opts(id self, SEL _cmd, NSURL *url, NSDictionary *opts, id completion) {
    PRParseItemIdFromURL(url, @"openURL");
    return orig_openURL_opts ? orig_openURL_opts(self, _cmd, url, opts, completion) : NO;
}
static BOOL (*orig_openURL)(id, SEL, NSURL *) = NULL;
static BOOL PR_openURL(id self, SEL _cmd, NSURL *url) {
    PRParseItemIdFromURL(url, @"openURL");
    return orig_openURL ? orig_openURL(self, _cmd, url) : NO;
}
static NSURLSessionDataTask *(*orig_dataTaskCB)(id, SEL, NSURLRequest *, PRNetCB) = NULL;
static NSURLSessionDataTask *PR_dataTaskCB(id self, SEL _cmd, NSURLRequest *req, PRNetCB cb) {
    PRParseItemIdFromURL(req.URL, @"网络请求");
    if (req.HTTPBody) {
        NSString *bs = [[NSString alloc] initWithData:req.HTTPBody encoding:NSUTF8StringEncoding];
        // mtop 请求体常是 form-urlencoded，先解码再按字段名精确抽取
        NSString *dec = [bs stringByRemovingPercentEncoding] ?: bs;
        NSString *found = PRFindIdByPatterns(dec, @[@"\"itemNumId\"\\s*:\\s*\"?([0-9]{9,15})",
                                                    @"\"itemId\"\\s*:\\s*\"?([0-9]{9,15})",
                                                    @"\"item_id\"\\s*:\\s*\"?([0-9]{9,15})",
                                                    @"\"auctionId\"\\s*:\\s*\"?([0-9]{9,15})"]);
        if (!found) {
            NSString *lu = req.URL.absoluteString.lowercaseString ?: @"";
            if ([lu rangeOfString:@"detail.getdetail"].location != NSNotFound ||
                [lu rangeOfString:@"pcdetail"].location != NSNotFound) {
                found = PRExtractItemId(dec);
            }
        }
        if (found) PRSetItemId(found, @"POST body");
    }
    if (!orig_dataTaskCB) return nil;
    if (!cb) return orig_dataTaskCB(self, _cmd, req, cb);
    PRNetCB wrapped = ^(NSData *data, NSURLResponse *resp, NSError *err) {
        @try { PRScanResponseForItemId(data, req.URL); } @catch (NSException *e) {}
        @try { PRScanResponseForPrice(data, req.URL); } @catch (NSException *e) {}
        cb(data, resp, err);
    };
    return orig_dataTaskCB(self, _cmd, req, wrapped);
}
static void (*orig_loadRequest)(id, SEL, NSURLRequest *) = NULL;
static void PR_loadRequest(id self, SEL _cmd, NSURLRequest *req) {
    PRParseItemIdFromURL(req.URL, @"WebView");
    if (orig_loadRequest) orig_loadRequest(self, _cmd, req);
}

#pragma mark - Constructor：安装 hook
static void PRInstallHooks(void) {
    // 商品详情页 VC
    Class detail = objc_getClass("TBXDetailViewController");
    if (detail) {
        Method m = class_getInstanceMethod(detail, @selector(viewDidAppear:));
        if (m) {
            orig_viewDidAppear = (void(*)(id,SEL,BOOL))method_getImplementation(m);
            method_setImplementation(m, (IMP)PR_viewDidAppear);
            PRLog(@"hook TBXDetailViewController viewDidAppear 成功");
        } else PRLog(@"TBXDetailViewController 无 viewDidAppear");
    } else PRLog(@"未找到 TBXDetailViewController 类");
    // UIApplication openURL
    Method mo1 = class_getInstanceMethod([UIApplication class], @selector(openURL:));
    if (mo1) { orig_openURL = (BOOL(*)(id,SEL,NSURL*))method_getImplementation(mo1); method_setImplementation(mo1, (IMP)PR_openURL); }
    Method mo2 = class_getInstanceMethod([UIApplication class], @selector(openURL:options:completionHandler:));
    if (mo2) { orig_openURL_opts = (BOOL(*)(id,SEL,NSURL*,NSDictionary*,id))method_getImplementation(mo2); method_setImplementation(mo2, (IMP)PR_openURL_opts); }
    PRLog(@"hook openURL 完成");
    // NSURLSession
    Class sess = [NSURLSession class];
    Method md = class_getInstanceMethod(sess, @selector(dataTaskWithRequest:completionHandler:));
    if (md) { orig_dataTaskCB = (NSURLSessionDataTask*(*)(id,SEL,NSURLRequest*,PRNetCB))method_getImplementation(md); method_setImplementation(md, (IMP)PR_dataTaskCB); PRLog(@"hook NSURLSession 完成"); }
    // WKWebView
    Class wk = objc_getClass("WKWebView");
    if (wk) {
        Method ml = class_getInstanceMethod(wk, @selector(loadRequest:));
        if (ml) { orig_loadRequest = (void(*)(id,SEL,NSURLRequest*))method_getImplementation(ml); method_setImplementation(ml, (IMP)PR_loadRequest); PRLog(@"hook WKWebView 完成"); }
    }
}

__attribute__((constructor)) static void PRInit(void) {
    @autoreleasepool {
        PRLog([NSString stringWithFormat:@"淘宝比价助手 %@ 已加载", PRVersion]);
        // 给 VC 加点击方法
        class_addMethod([UIViewController class], @selector(pr_onFloatTap), (IMP)PR_onFloatTap, "v@:");
        PRInstallHooks();
    }
}
