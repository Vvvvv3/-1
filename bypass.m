#import <Foundation/Foundation.h>
#import <StoreKit/StoreKit.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSMutableArray *gObservers = nil;
static Class gFakeTxClass = Nil;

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

static UIWindow *getKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) return w;
            }
        }
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

static void showToast(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = getKeyWindow();
        if (!window) return;

        UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(20, 80, window.bounds.size.width - 40, 44)];
        toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.82];
        toast.textColor = [UIColor yellowColor];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.font = [UIFont systemFontOfSize:13];
        toast.numberOfLines = 2;
        toast.layer.cornerRadius = 8;
        toast.clipsToBounds = YES;
        toast.text = text;
        toast.alpha = 0;
        [window addSubview:toast];
        [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1; } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.4 delay:2.5 options:0 animations:^{ toast.alpha = 0; } completion:^(BOOL done) {
                [toast removeFromSuperview];
            }];
        }];
    });
}

static void showDebugPanel(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = getKeyWindow();
        if (!window) return;

        UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(10, 80, window.bounds.size.width - 20, 320)];
        panel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.86];
        panel.layer.cornerRadius = 10;
        panel.clipsToBounds = YES;

        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(5, 5, panel.bounds.size.width - 10, panel.bounds.size.height - 35)];
        tv.backgroundColor = [UIColor clearColor];
        tv.textColor = [UIColor yellowColor];
        tv.font = [UIFont systemFontOfSize:10];
        tv.text = text;
        tv.editable = NO;
        [panel addSubview:tv];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.frame = CGRectMake(panel.bounds.size.width - 60, panel.bounds.size.height - 30, 50, 25);
        [close setTitle:@"关闭" forState:UIControlStateNormal];
        [close addTarget:panel action:@selector(removeFromSuperview) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:close];

        [window addSubview:panel];
    });
}

static BOOL classHasOwnMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL has = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) { has = YES; break; }
    }
    free(methods);
    return has;
}

static void setupFakeTxClass(void) {
    Class base = NSClassFromString(@"SKPaymentTransaction");
    if (!base || gFakeTxClass) return;
    gFakeTxClass = objc_allocateClassPair(base, "FakeSKPaymentTransaction", 0);
    if (!gFakeTxClass) return;

    class_addMethod(gFakeTxClass, @selector(transactionState), imp_implementationWithBlock(^NSInteger(id self) {
        return SKPaymentTransactionStatePurchased;
    }), "q@:");

    class_addMethod(gFakeTxClass, @selector(transactionIdentifier), imp_implementationWithBlock(^NSString *(id self) {
        NSString *s = objc_getAssociatedObject(self, "fake_id");
        if (!s) {
            s = [NSString stringWithFormat:@"fake-%lld",
                 (long long)([[NSDate date] timeIntervalSince1970] * 1000)];
            objc_setAssociatedObject(self, "fake_id", s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return s;
    }), "@@:");

    class_addMethod(gFakeTxClass, @selector(transactionDate), imp_implementationWithBlock(^NSDate *(id self) {
        return [NSDate date];
    }), "@@:");

    class_addMethod(gFakeTxClass, @selector(payment), imp_implementationWithBlock(^id(id self) {
        return objc_getAssociatedObject(self, "fake_payment");
    }), "@@:");

    class_addMethod(gFakeTxClass, @selector(transactionReceipt), imp_implementationWithBlock(^NSData *(id self) {
        return [NSData data];
    }), "@@:");

    class_addMethod(gFakeTxClass, @selector(error), imp_implementationWithBlock(^id(id self) {
        return nil;
    }), "@@:");

    objc_registerClassPair(gFakeTxClass);
    IAPLog(@"FakeSKPaymentTransaction created");
}

static id makeFakeTx(id payment) {
    setupFakeTxClass();
    if (!gFakeTxClass) return nil;
    id tx = class_createInstance(gFakeTxClass, 0);
    if (!tx) return nil;
    objc_setAssociatedObject(tx, "fake_payment", payment, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return tx;
}

static void notifyObservers(SKPaymentQueue *queue, id tx) {
    NSArray *arr = @[tx];
    NSMutableArray *targets = [NSMutableArray array];

    @synchronized (gObservers) {
        [targets addObjectsFromArray:gObservers];
    }

    SEL sel = NSSelectorFromString(@"transactionObservers");
    if ([queue respondsToSelector:sel]) {
        id obs = ((id(*)(id, SEL))objc_msgSend)(queue, sel);
        if ([obs isKindOfClass:[NSArray class]]) {
            for (id o in (NSArray *)obs)
                if (![targets containsObject:o]) [targets addObject:o];
        } else if ([obs isKindOfClass:[NSSet class]]) {
            for (id o in (NSSet *)obs)
                if (![targets containsObject:o]) [targets addObject:o];
        }
    }

    if ([queue respondsToSelector:@selector(delegate)]) {
        id d = ((id(*)(id, SEL))objc_msgSend)(queue, @selector(delegate));
        if (d && ![targets containsObject:d]) [targets addObject:d];
    }

    IAPLog(@"notify %lu targets", (unsigned long)targets.count);
    for (id obs in targets) {
        if ([obs respondsToSelector:@selector(paymentQueue:updatedTransactions:)]) {
            ((void(*)(id, SEL, id, id))objc_msgSend)(obs,
                @selector(paymentQueue:updatedTransactions:), queue, arr);
        }
    }
}

static void my_addPayment(id self, SEL _cmd, id payment) {
    NSString *pid = @"(nil)";
    if ([payment respondsToSelector:@selector(productIdentifier)])
        pid = [payment productIdentifier] ?: @"(nil)";

    IAPLog(@"addPayment intercepted: %@", pid);
    showToast([NSString stringWithFormat:@"拦截购买: %@", pid]);

    id tx = makeFakeTx(payment);
    if (!tx) { showToast(@"伪造交易失败"); return; }

    SKPaymentQueue *queue = (SKPaymentQueue *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        notifyObservers(queue, tx);
        showToast([NSString stringWithFormat:@"已发放: %@", pid]);
    });
}

static void my_finishTransaction(id self, SEL _cmd, id tx) {
    IAPLog(@"finishTransaction ignored");
}

static void my_addObserver(id self, SEL _cmd, id observer) {
    if (!observer) return;
    @synchronized (gObservers) {
        for (id o in gObservers) if (o == observer) return;
        [gObservers addObject:observer];
    }
    IAPLog(@"addTransactionObserver -> %@ (total %lu)", observer, (unsigned long)gObservers.count);
}

static void my_removeObserver(id self, SEL _cmd, id observer) {
    if (!observer) return;
    @synchronized (gObservers) { [gObservers removeObject:observer]; }
    IAPLog(@"removeTransactionObserver -> %@", observer);
}

static BOOL my_canMakePayments(id self, SEL _cmd) { return YES; }
static BOOL my_canMakePaymentsUsingNetworks(id self, SEL _cmd, id networks) { return YES; }

static void hookQueueMethodsOnClass(Class cls, BOOL isBase) {
    SEL sels[] = {
        @selector(addPayment:),
        @selector(finishTransaction:),
        @selector(addTransactionObserver:),
        @selector(removeTransactionObserver:)
    };
    IMP imps[] = {
        (IMP)my_addPayment,
        (IMP)my_finishTransaction,
        (IMP)my_addObserver,
        (IMP)my_removeObserver
    };

    for (int i = 0; i < 4; i++) {
        if (isBase || classHasOwnMethod(cls, sels[i])) {
            Method m = class_getInstanceMethod(cls, sels[i]);
            if (m) method_setImplementation(m, imps[i]);
        }
    }
}

static id makeFakeProduct(NSString *pid) {
    Class pClass = NSClassFromString(@"SKProduct");
    if (!pClass) return nil;
    id p = class_createInstance(pClass, 0);
    if (!p) return nil;

    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList(pClass, &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *name = ivar_getName(ivars[i]);
        if (!name) continue;
        if (strstr(name, "productIdentifier"))
            object_setIvar(p, ivars[i], pid);
        else if (strstr(name, "localizedTitle"))
            object_setIvar(p, ivars[i], pid);
        else if (strstr(name, "localizedDescription"))
            object_setIvar(p, ivars[i], @"Coin Pack");
        else if (strstr(name, "priceLocale"))
            object_setIvar(p, ivars[i], [NSLocale localeWithLocaleIdentifier:@"en_US"]);
        else if (strstr(name, "price"))
            object_setIvar(p, ivars[i], [NSDecimalNumber decimalNumberWithString:@"0.99"]);
    }
    free(ivars);
    return p;
}

static void my_productsRequest_start(id self, SEL _cmd) {
    IAPLog(@"SKProductsRequest start intercepted");

    id ids = nil;
    Class c = object_getClass(self);
    while (c && !ids) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(c, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *name = ivar_getName(ivars[i]);
            if (name && strstr(name, "roductIdentifier")) {
                id v = object_getIvar(self, ivars[i]);
                if ([v isKindOfClass:[NSSet class]] || [v isKindOfClass:[NSArray class]]) {
                    ids = v;
                    break;
                }
            }
        }
        free(ivars);
        c = class_getSuperclass(c);
    }

    NSArray *idList = ids ? (NSArray *)[ids allObjects] : @[];
    IAPLog(@"requested products: %@", idList);
    showToast([NSString stringWithFormat:@"请求商品: %@", [idList componentsJoinedByString:@","]]);

    NSMutableArray *products = [NSMutableArray array];
    for (id pid in idList) {
        if (![pid isKindOfClass:[NSString class]]) continue;
        id p = makeFakeProduct(pid);
        if (p) [products addObject:p];
    }

    Class respClass = NSClassFromString(@"SKProductsResponse");
    id resp = respClass ? class_createInstance(respClass, 0) : nil;
    if (resp) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(respClass, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *name = ivar_getName(ivars[i]);
            if (!name) continue;
            if (strstr(name, "products"))
                object_setIvar(resp, ivars[i], products);
            else if (strstr(name, "invalid"))
                object_setIvar(resp, ivars[i], @[]);
        }
        free(ivars);
    }

    id delegate = nil;
    @try { delegate = [self valueForKey:@"delegate"]; } @catch (NSException *e) {}
    if (!delegate) {
        Class dc = object_getClass(self);
        while (dc && !delegate) {
            unsigned int count = 0;
            Ivar *ivars = class_copyIvarList(dc, &count);
            for (unsigned int i = 0; i < count; i++) {
                const char *name = ivar_getName(ivars[i]);
                if (name && strstr(name, "elegate"))
                    delegate = object_getIvar(self, ivars[i]);
            }
            free(ivars);
            dc = class_getSuperclass(dc);
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        if (delegate && resp && [delegate respondsToSelector:@selector(productsRequest:didReceiveResponse:)]) {
            ((void(*)(id, SEL, id, id))objc_msgSend)(delegate,
                @selector(productsRequest:didReceiveResponse:), self, resp);
            IAPLog(@"fake products delivered: %lu", (unsigned long)products.count);
            showToast([NSString stringWithFormat:@"已返回假商品 %lu 个", (unsigned long)products.count]);
        }
        if (delegate && [delegate respondsToSelector:@selector(requestDidFinish:)]) {
            ((void(*)(id, SEL, id))objc_msgSend)(delegate, @selector(requestDidFinish:), self);
        }
    });
}

static BOOL containsKeyword(NSString *s) {
    NSArray *kws = @[@"coin", @"gold", @"money", @"hint", @"reward", @"purchase", @"buy",
                     @"iap", @"store", @"shop", @"billing", @"product", @"transaction",
                     @"payment", @"receipt", @"verify", @"inapp", @"sku"];
    for (NSString *k in kws) {
        if ([s rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound)
            return YES;
    }
    return NO;
}

static NSString *scanCandidatesText(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendString:@"IAPBypass v2 诊断\n"];

    Class qClass = NSClassFromString(@"SKPaymentQueue");
    Class dqClass = object_getClass([SKPaymentQueue defaultQueue]);
    [out appendFormat:@"defaultQueue: %s (base %s)\n", class_getName(dqClass), qClass ? class_getName(qClass) : "nil"];

    NSMutableArray *qSubs = [NSMutableArray array];
    NSMutableArray *pSubs = [NSMutableArray array];
    Class pClass = NSClassFromString(@"SKProductsRequest");

    int num = objc_getClassList(NULL, 0);
    Class *classes = (Class *)malloc(sizeof(Class) * num);
    num = objc_getClassList(classes, num);

    NSMutableArray *candidates = [NSMutableArray array];

    for (int i = 0; i < num; i++) {
        Class c = classes[i];
        const char *cn = class_getName(c);
        if (!cn) continue;
        NSString *name = [NSString stringWithUTF8String:cn];

        Class sup = class_getSuperclass(c);
        while (sup) {
            if (qClass && sup == qClass) [qSubs addObject:name];
            if (pClass && sup == pClass) [pSubs addObject:name];
            sup = class_getSuperclass(sup);
        }

        if (candidates.count >= 35) continue;

        BOOL classMatch = containsKeyword(name) || [name hasPrefix:@"_TtC"] || [name containsString:@"StoreKit"];
        NSMutableArray *mHits = [NSMutableArray array];

        unsigned int mc = 0;
        Method *methods = class_copyMethodList(c, &mc);
        for (unsigned int j = 0; j < mc; j++) {
            NSString *mn = NSStringFromSelector(method_getName(methods[j]));
            if (containsKeyword(mn)) {
                [mHits addObject:mn];
                if (mHits.count >= 3) break;
            }
        }
        free(methods);

        if (mHits.count > 0) {
            NSString *line = [NSString stringWithFormat:@"%@: %@", name, [mHits componentsJoinedByString:@","]];
            [candidates addObject:line];
        } else if (classMatch && candidates.count < 20) {
            [candidates addObject:name];
        }
    }
    free(classes);

    [out appendFormat:@"QueueSubs: %@\n", [qSubs componentsJoinedByString:@","] ?: @"-"];
    [out appendFormat:@"ProductsSubs: %@\n", [pSubs componentsJoinedByString:@","] ?: @"-"];
    [out appendString:@"--- 候选类/方法 ---\n"];
    for (NSString *line in candidates) [out appendFormat:@"%@\n", line];

    return out;
}

__attribute__((constructor))
static void initIAPBypass(void) {
    @autoreleasepool {
        gObservers = [NSMutableArray array];
        setupFakeTxClass();

        IAPLog(@"v2 loaded: %@", [[NSProcessInfo processInfo] operatingSystemVersionString]);

        Class qBase = NSClassFromString(@"SKPaymentQueue");
        if (qBase) {
            hookQueueMethodsOnClass(qBase, YES);

            Method cm = class_getClassMethod(qBase, @selector(canMakePayments));
            if (cm) method_setImplementation(cm, (IMP)my_canMakePayments);

            SEL cmn = NSSelectorFromString(@"canMakePaymentsUsingNetworks:");
            Method cmnM = class_getClassMethod(qBase, cmn);
            if (cmnM) method_setImplementation(cmnM, (IMP)my_canMakePaymentsUsingNetworks);

            int num = objc_getClassList(NULL, 0);
            Class *classes = (Class *)malloc(sizeof(Class) * num);
            num = objc_getClassList(classes, num);
            for (int i = 0; i < num; i++) {
                Class c = classes[i];
                if (c == qBase) continue;
                Class sup = class_getSuperclass(c);
                BOOL isSub = NO;
                while (sup) {
                    if (sup == qBase) { isSub = YES; break; }
                    sup = class_getSuperclass(sup);
                }
                if (isSub) {
                    hookQueueMethodsOnClass(c, NO);
                    IAPLog(@"hooked queue subclass: %s", class_getName(c));
                }
            }
            free(classes);
        }

        Class reqBase = NSClassFromString(@"SKProductsRequest");
        if (reqBase) {
            Method m = class_getInstanceMethod(reqBase, @selector(start));
            if (m) method_setImplementation(m, (IMP)my_productsRequest_start);
            IAPLog(@"SKProductsRequest hooked");
        }

        IAPLog(@"v2 hooks installed");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            showToast(@"IAPBypass v2 loaded");
        });

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            NSString *text = scanCandidatesText();
            IAPLog(@"scan:\n%@", text);
            showDebugPanel(text);
        });
    }
}
