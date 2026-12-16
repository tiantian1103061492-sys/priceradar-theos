/*
 * PriceRadarTweak —— 京东(com.360buy.jdmobile)注入式领券 + 自检版 v2
 *
 * 关键改动（自包含）：
 *   - 不依赖 substrate / MSHookMessageEx（巨魔 TrollFools 注入环境通常没有）
 *   - 用 Objective-C runtime 的 method_setImplementation 直接替换 IMP，零外部依赖
 *   - 启动弹窗 + 写调试文件，注入后可直接确认是否生效
 *
 * 类名/selector 来源：对砸壳 jd.ipa 的 ObjC 元数据解析，见 Analysis/jd_objc_map.txt
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const PRDebugPath = @"/var/mobile/Media/PriceRadar_debug.txt";
static NSString *const PREventsKey = @"pr_events";

#pragma mark - 日志（写文件 + NSLog）

static void PRLog(NSString *msg) {
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:PRDebugPath]) {
        [line writeToFile:PRDebugPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:PRDebugPath];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        }
    }
    NSLog(@"[PriceRadar] %@", msg);
}

static void PRSaveEvent(NSString *event, NSString *detail) {
    NSMutableArray *arr = [[[NSUserDefaults standardUserDefaults] arrayForKey:PREventsKey] mutableCopy]
                          ?: [NSMutableArray array];
    [arr addObject:@{@"date":[NSDate date], @"event":event, @"detail":detail ?: @""}];
    if (arr.count > 200) [arr removeObjectsInRange:NSMakeRange(0, arr.count-200)];
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:PREventsKey];
    PRLog([NSString stringWithFormat:@"EVENT %@ | %@", event, detail ?: @""]);
}

#pragma mark - 弹窗自检

static void PRAlert(NSString *msg) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIAlertView *av = [[UIAlertView alloc] initWithTitle:@"PriceRadar 已注入"
                                                     message:msg
                                                    delegate:nil
                                           cancelButtonTitle:@"好的"
                                           otherButtonTitles:nil];
        [av show];
    });
}

#pragma mark - 通用 hook：直接替换 IMP，不依赖 substrate

static IMP PRHook(const char *clsName, const char *selName, IMP newImp) {
    Class cls = objc_getClass(clsName);
    if (!cls) { PRLog([NSString stringWithFormat:@"MISS class %s", clsName]); return NULL; }
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { PRLog([NSString stringWithFormat:@"MISS method %s %s", clsName, selName]); return NULL; }
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, newImp);
    PRLog([NSString stringWithFormat:@"HOOK OK %s %s", clsName, selName]);
    return orig;
}

#pragma mark - 各 hook 的新实现

static IMP orig_receiveCoupon = NULL;
static void PR_receiveCoupon(id self, SEL _cmd) {
    PRSaveEvent(@"product_coupon", NSStringFromClass([self class]));
    PRAlert(@"商品券 hook 触发：_receiveCoupon");
    if (orig_receiveCoupon) ((void(*)(id,SEL))orig_receiveCoupon)(self, _cmd);
}

static IMP orig_memberCoupon = NULL;
static void PR_memberCoupon(id self, SEL _cmd, id arg) {
    PRSaveEvent(@"member_auto_coupon", NSStringFromClass([self class]));
    if (orig_memberCoupon) ((void(*)(id,SEL,id))orig_memberCoupon)(self, _cmd, arg);
}

static IMP orig_couponTap = NULL;
static void PR_couponTap(id self, SEL _cmd, id model, id indexPath) {
    PRSaveEvent(@"benefit_coupon_tap", @"couponTapWithModel");
    if (orig_couponTap) ((void(*)(id,SEL,id,id))orig_couponTap)(self, _cmd, model, indexPath);
}

static IMP orig_batchReceive = NULL;
static void PR_batchReceive(id self, SEL _cmd, id list, id type, BOOL show, id completion) {
    PRSaveEvent(@"cart_batch_receive", [NSString stringWithFormat:@"list=%@ type=%@", list, type]);
    if (orig_batchReceive) ((void(*)(id,SEL,id,id,BOOL,id))orig_batchReceive)(self, _cmd, list, type, show, completion);
}

#pragma mark - 入口

__attribute__((constructor)) static void PRInit(void) {
    [@"" writeToFile:PRDebugPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    PRLog(@"=== PriceRadar dylib LOADED (v2 self-contained) ===");

    orig_receiveCoupon = PRHook("SCSProductCouponContentCell", "_receiveCoupon", (IMP)PR_receiveCoupon);
    orig_memberCoupon  = PRHook("PDPopPreferencesView", "forceOpenBrandMemberAutoGetCoupon:", (IMP)PR_memberCoupon);
    orig_couponTap     = PRHook("PDPopPreferencesView", "couponTapWithModel:indexPath:", (IMP)PR_couponTap);
    orig_batchReceive  = PRHook("SCartCheckoutHandle", "batchReceiveCouponList:type:showLoading:completion:", (IMP)PR_batchReceive);

    PRLog(@"=== hook install done ===");
    PRAlert(@"注入成功！调试文件 PriceRadar_debug.txt 已写入 /var/mobile/Media/。进入商品详情点券可触发。");
}
