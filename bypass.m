#import <Foundation/Foundation.h>
#import <StoreKit/StoreKit.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static IMP origTransactionState = NULL;
static IMP origTransactionIdentifier = NULL;
static IMP origTransactionReceipt = NULL;

static void IAPLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[IAPBypass] %@", msg);
    static NSString *logPath;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        logPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"iap_bypass.log"];
    });
    @synchronized (logPath) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:logPath])
            [fm createFileAtPath:logPath contents:nil attributes:nil];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[[msg stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        }
    }
}

static void showToast(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) { window = w; break; }
                }
            }
            if (window) break;
        }
        if (!window) return;

        UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(20, 80, window.bounds.size.width - 40, 44)];
        toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.8];
        toast.textColor = [UIColor yellowColor];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.font = [UIFont systemFontOfSize:14];
        toast.numberOfLines = 2;
        toast.layer.cornerRadius = 8;
        toast.clipsToBounds = YES;
        toast.text = text;
        toast.alpha = 0;
        [window addSubview:toast];
        [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1; } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.4 delay:2.0 options:0 animations:^{ toast.alpha = 0; } completion:^(BOOL done) {
                [toast removeFromSuperview];
            }];
        }];
    });
}

static IMP hookInstanceMethod(Class cls, SEL sel, IMP newImp) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        IAPLog(@"method %@ not found on %@", NSStringFromSelector(sel), NSStringFromClass(cls));
        return NULL;
    }
    return method_setImplementation(m, newImp);
}

static SKPaymentTransaction *makeFakeTransaction(SKPayment *payment) {
    Class txClass = NSClassFromString(@"SKPaymentTransaction");
    if (!txClass) return nil;

    id tx = nil;
    @try { tx = [[txClass alloc] init]; } @catch (NSException *e) {}
    if (!tx) tx = class_createInstance(txClass, 0);
    if (!tx) return nil;

    objc_setAssociatedObject(tx, "fake_tx", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tx, "fake_payment", payment, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    @try { [tx setValue:payment forKey:@"payment"]; } @catch (NSException *e) {}

    NSString *fakeId = [NSString stringWithFormat:@"fake-%lld",
                        (long long)([[NSDate date] timeIntervalSince1970] * 1000)];
    @try { [tx setValue:fakeId forKey:@"transactionIdentifier"]; } @catch (NSException *e) {}
    @try { [tx setValue:[NSDate date] forKey:@"transactionDate"]; } @catch (NSException *e) {}

    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList(txClass, &count);
    for (unsigned int i = 0; i < count; i++) {
        Ivar iv = ivars[i];
        const char *name = ivar_getName(iv);
        if (!name) continue;
        NSString *n = [NSString stringWithUTF8String:name];
        if ([n containsString:@"payment"] && ![n containsString:@"Identifier"]) {
            object_setIvar(tx, iv, payment);
        } else if ([n containsString:@"transactionIdentifier"]) {
            object_setIvar(tx, iv, fakeId);
        } else if ([n containsString:@"transactionDate"]) {
            object_setIvar(tx, iv, [NSDate date]);
        }
    }
    free(ivars);
    return tx;
}

static void notifyObservers(SKPaymentQueue *queue, SKPaymentTransaction *tx) {
    NSArray *arr = @[tx];
    NSMutableArray *targets = [NSMutableArray array];

    SEL observersSel = NSSelectorFromString(@"transactionObservers");
    if ([queue respondsToSelector:observersSel]) {
        typedef id (*id_msgSend)(id, SEL);
        id observers = ((id_msgSend)objc_msgSend)(queue, observersSel);
        if ([observers isKindOfClass:[NSArray class]])
            [targets addObjectsFromArray:observers];
    }
    id delegate = queue.delegate;
    if (delegate && ![targets containsObject:delegate])
        [targets addObject:delegate];

    for (id obs in targets) {
        if ([obs respondsToSelector:@selector(paymentQueue:updatedTransactions:)]) {
            typedef void (*void_msgSend_id_id)(id, SEL, id, id);
            ((void_msgSend_id_id)objc_msgSend)(obs,
                @selector(paymentQueue:updatedTransactions:), queue, arr);
        }
    }
}

static void my_addPayment(id self, SEL _cmd, SKPayment *payment) {
    NSString *pid = payment.productIdentifier ?: @"(nil)";
    IAPLog(@"addPayment intercepted: %@", pid);
    showToast([NSString stringWithFormat:@"IAPBypass 拦截: %@", pid]);

    SKPaymentQueue *queue = (SKPaymentQueue *)self;
    SKPaymentTransaction *tx = makeFakeTransaction(payment);
    if (!tx) { showToast(@"伪造交易失败"); return; }

    dispatch_async(dispatch_get_main_queue(), ^{
        notifyObservers(queue, tx);
        showToast([NSString stringWithFormat:@"已发放: %@", pid]);
    });
}

static void my_finishTransaction(id self, SEL _cmd, SKPaymentTransaction *tx) {
    IAPLog(@"finishTransaction (ignored)");
}

static NSInteger my_transactionState(id self, SEL _cmd) {
    if (objc_getAssociatedObject(self, "fake_tx")) return SKPaymentTransactionStatePurchased;
    if (origTransactionState)
        return ((NSInteger (*)(id, SEL))origTransactionState)(self, _cmd);
    return SKPaymentTransactionStateFailed;
}

static NSString *my_transactionIdentifier(id self, SEL _cmd) {
    if (objc_getAssociatedObject(self, "fake_tx")) {
        static int counter = 0;
        return [NSString stringWithFormat:@"fake-%lld-%d",
                (long long)[[NSDate date] timeIntervalSince1970], counter++];
    }
    if (origTransactionIdentifier)
        return ((NSString *(*)(id, SEL))origTransactionIdentifier)(self, _cmd);
    return nil;
}

static NSData *my_transactionReceipt(id self, SEL _cmd) {
    if (objc_getAssociatedObject(self, "fake_tx")) return [NSData data];
    if (origTransactionReceipt)
        return ((NSData *(*)(id, SEL))origTransactionReceipt)(self, _cmd);
    return nil;
}

static BOOL my_canMakePayments(id self, SEL _cmd) { return YES; }

__attribute__((constructor))
static void initIAPBypass(void) {
    @autoreleasepool {
        IAPLog(@"loaded: %@", [[NSProcessInfo processInfo] operatingSystemVersionString]);
        showToast(@"IAPBypass 已加载");

        Class queueClass = NSClassFromString(@"SKPaymentQueue");
        Class txClass = NSClassFromString(@"SKPaymentTransaction");
        if (!queueClass || !txClass) {
            IAPLog(@"StoreKit1 classes missing");
            showToast(@"StoreKit1 类缺失（可能是 StoreKit2）");
            return;
        }

        hookInstanceMethod(queueClass, @selector(addPayment:), (IMP)my_addPayment);
        hookInstanceMethod(queueClass, @selector(finishTransaction:), (IMP)my_finishTransaction);

        Method cm = class_getClassMethod(queueClass, @selector(canMakePayments));
        if (cm) method_setImplementation(cm, (IMP)my_canMakePayments);

        origTransactionState = hookInstanceMethod(txClass, @selector(transactionState), (IMP)my_transactionState);
        origTransactionIdentifier = hookInstanceMethod(txClass, @selector(transactionIdentifier), (IMP)my_transactionIdentifier);
        origTransactionReceipt = hookInstanceMethod(txClass, @selector(transactionReceipt), (IMP)my_transactionReceipt);

        IAPLog(@"hooks installed");
        showToast(@"hooks installed");
    }
}
