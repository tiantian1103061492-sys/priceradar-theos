/*
 * Tweak.xm —— PriceRadarTweak（京东 / com.360buy.jdmobile）
 *
 * 目标：
 *   1) 自动领取可领优惠券（商品详情页单券 + 优惠弹层会员券）
 *   2) 记录领券/价格事件到本地，供价格监控侧读取
 *
 * 类名 / selector 来源：对砸壳 jd.ipa 做 Mach-O Objective-C 运行期元数据
 *   解析得到，完整映射见 PriceRadar/Analysis/jd_objc_map.txt。非猜测。
 *
 * 稳定性设计：
 *   - 所有 hook 均 %orig 透传，不拦截、不篡改官方返回值/参数
 *   - 方法签名的参数个数严格按 selector 冒号数（Objective-C 派发只认冒号数）
 *   - 自动触发带去重标记 + dispatch_once 风格，避免重复领券/死循环
 *   - 用 objc_getAssociatedObject 做去重，不改对象 ivar 布局
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// 京东私有类不在公开 SDK 中，前向声明为 UIView 子类，让编译器认识 window / 消息发送
@interface SCSProductCouponContentCell : UIView
- (void)_receiveCoupon;
@end
@interface FSSProductListRightView : UIView
@end
@interface PDPopPreferencesView : UIView
@end
@interface SCartCheckoutHandle : NSObject
@end
@interface SCSCartBatchReceiveCouponNetWork : NSObject
- (void)setCanReceiveCouponList:(id)list;
@end

static NSString *const PRAppGroup = @"group.com.priceradar.shared";
static NSString *const PREnabledKey = @"pr_enabled";
static NSString *const PRAutoCouponKey = @"pr_auto_coupon";

#pragma mark - 开关

static BOOL PREnabled(void) {
    NSUserDefaults *ud = [[NSUserDefaults alloc] initWithSuiteName:PRAppGroup];
    id v = [ud objectForKey:PREnabledKey];
    if (v == nil) v = [[NSUserDefaults standardUserDefaults] objectForKey:PREnabledKey];
    return v ? [v boolValue] : YES; // 默认开
}

static BOOL PRAutoCoupon(void) {
    NSUserDefaults *ud = [[NSUserDefaults alloc] initWithSuiteName:PRAppGroup];
    id v = [ud objectForKey:PRAutoCouponKey];
    if (v == nil) v = [[NSUserDefaults standardUserDefaults] objectForKey:PRAutoCouponKey];
    return v ? [v boolValue] : YES; // 默认开
}

#pragma mark - 事件记录

static void PRSaveEvent(NSString *event, NSString *detail) {
    if (!PREnabled()) return;
    NSMutableArray *arr = [NSMutableArray array];
    NSUserDefaults *ud = [[NSUserDefaults alloc] initWithSuiteName:PRAppGroup];
    NSArray *existing = [ud arrayForKey:@"pr_events"];
    if (existing) [arr addObjectsFromArray:existing];
    [arr addObject:@{@"date": [NSDate date], @"event": event, @"detail": detail ?: @""}];
    if (arr.count > 200) [arr removeObjectsInRange:NSMakeRange(0, arr.count - 200)];
    [ud setObject:arr forKey:@"pr_events"];
    [ud synchronize];
    // 兜底：也写一份到标准域，方便不配 App Group 时读取
    NSMutableArray *fb = [[[NSUserDefaults standardUserDefaults] arrayForKey:@"pr_events"] mutableCopy] ?: [NSMutableArray array];
    [fb addObject:@{@"date": [NSDate date], @"event": event, @"detail": detail ?: @""}];
    if (fb.count > 200) [fb removeObjectsInRange:NSMakeRange(0, fb.count - 200)];
    [[NSUserDefaults standardUserDefaults] setObject:fb forKey:@"pr_events"];
    NSLog(@"[PriceRadar] %@ | %@", event, detail ?: @"");
}

#pragma mark - 去重标记（associated object，不改 ivar）

static char kPRAutoFlag;

static BOOL PRFlag(id obj) {
    if (!obj) return NO;
    return [objc_getAssociatedObject(obj, &kPRAutoFlag) boolValue];
}
static void PRSetFlag(id obj) {
    if (!obj) return;
    objc_setAssociatedObject(obj, &kPRAutoFlag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - 商品详情页：单券领取
// 来源：[SCSProductCouponContentCell _receiveCoupon]（无参数，最稳）
%hook SCSProductCouponContentCell

- (void)_receiveCoupon {
    PRSaveEvent(@"product_coupon_tap", NSStringFromClass([self class]));
    %orig;
}

// cell 显示后自动触发一次领取（带去重，延迟到下一 runloop 避免影响布局）
- (void)didMoveToWindow {
    %orig;
    if (!PREnabled() || !PRAutoCoupon()) return;
    if (PRFlag(self)) return;
    if (self.window == nil) return;
    PRSetFlag(self);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if ([s respondsToSelector:@selector(_receiveCoupon)]) {
            PRSaveEvent(@"product_coupon_auto", @"auto _receiveCoupon");
            [s performSelector:@selector(_receiveCoupon)];
        }
    });
}

%end

#pragma mark - 商品列表页：券入口点击
// 来源：[FSSProductListRightView couponViewClicked:]
%hook FSSProductListRightView

- (void)couponViewClicked:(id)sender {
    PRSaveEvent(@"list_coupon_entry", NSStringFromClass([self class]));
    %orig;
}

%end

#pragma mark - 优惠弹层：券点击 / 会员自动领券
// 来源：PDPopPreferencesView
%hook PDPopPreferencesView

- (void)couponTapWithModel:(id)model indexPath:(id)indexPath {
    PRSaveEvent(@"benefit_coupon_tap", [NSString stringWithFormat:@"%@ | %@", model, indexPath]);
    %orig;
}

- (void)forceOpenBrandMemberAutoGetCoupon:(id)arg {
    PRSaveEvent(@"member_auto_coupon", NSStringFromClass([self class]));
    %orig;
}

%end

#pragma mark - 购物车：批量领券（观察，签名按冒号数对应）
// 来源：[SCartCheckoutHandle batchReceiveCouponList:type:showLoading:completion:]
%hook SCartCheckoutHandle

- (void)batchReceiveCouponList:(id)list type:(id)type showLoading:(BOOL)show completion:(id)completion {
    PRSaveEvent(@"cart_batch_receive", [NSString stringWithFormat:@"list=%@ type=%@", list, type]);
    %orig;
}

%end

#pragma mark - 可领券列表（观察）
// 来源：SCSCartBatchReceiveCouponNetWork canReceiveCouponList
%hook SCSCartBatchReceiveCouponNetWork

- (void)setCanReceiveCouponList:(id)list {
    PRSaveEvent(@"coupon_list_update", [NSString stringWithFormat:@"%lu", (unsigned long)[list isKindOfClass:[NSArray class]] ? [(NSArray *)list count] : 0]);
    %orig;
}

%end

#pragma mark - 网络层：只观察券接口 URL，透传原始 completion（不改回调）
%hook NSURLSession

- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    if (PREnabled()) {
        NSString *u = request.URL.absoluteString ?: @"";
        if ([u.lowercaseString rangeOfString:@"coupon"].location != NSNotFound) {
            PRSaveEvent(@"coupon_api", [u substringToIndex:MIN((NSUInteger)120, u.length)]);
        }
    }
    return %orig(request, completionHandler);
}

%end

#pragma mark - 入口

%ctor {
    NSLog(@"[PriceRadar] PriceRadarTweak loaded for JD, enabled=%d auto=%d", PREnabled(), PRAutoCoupon());
}
