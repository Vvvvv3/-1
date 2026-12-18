#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sqlite3.h>
#import <stdio.h>

static NSMutableArray<NSString *> *gLogs = nil;
static UITextView *gTextView = nil;

static void addLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    @synchronized (gLogs) {
        if (gLogs.count > 150) [gLogs removeObjectAtIndex:0];
        [gLogs addObject:s];
    }
    NSLog(@"[JavDBProbe] %@", s);
}

static NSString *buildReport(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"JavDB Probe v12\nOS: %@\nBundle: %@\n\n",
        NSProcessInfo.processInfo.operatingSystemVersionString,
        NSBundle.mainBundle.bundleIdentifier];

    [out appendString:@"--- Runtime URLs ---\n"];
    @synchronized (gLogs) {
        if (gLogs.count == 0) {
            [out appendString:@"(empty, 请先点播放/VIP后再点刷新)\n"];
        } else {
            for (NSString *l in gLogs) [out appendFormat:@"%@\n", l];
        }
    }

    [out appendString:@"\n--- Interesting Strings (urls/vip/play) ---\n"];
    NSArray *kws = @[@"http://", @"https://", @"/api/", @"vip", @"play_denied", @"crackPlayable", @"m3u8", @"getPayOrder", @"AuthInterceptor", @"token"];
    NSString *appPath = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/App.framework/App"];
    NSData *data = [NSData dataWithContentsOfFile:appPath];
    if (data) {
        const uint8_t *b = data.bytes;
        NSUInteger len = data.length;
        NSUInteger i = 0;
        int count = 0;
        while (i < len && count < 90) {
            if (b[i] >= 0x20 && b[i] <= 0x7E) {
                NSUInteger j = i;
                while (j < len && b[j] >= 0x20 && b[j] <= 0x7E && (j - i) < 200) j++;
                if (j - i >= 6) {
                    NSString *s = [[NSString alloc] initWithBytes:b + i length:j - i encoding:NSASCIIStringEncoding];
                    NSString *low = s.lowercaseString;
                    for (NSString *k in kws) {
                        if ([low containsString:k]) {
                            NSString *t = s.length > 160 ? [s substringToIndex:160] : s;
                            [out appendFormat:@"  %@\n", t];
                            count++;
                            break;
                        }
                    }
                }
                i = j;
            } else {
                i++;
            }
        }
    }

    if (out.length > 16000) {
        out = [[out substringToIndex:16000] mutableCopy];
    }
    return out;
}

static void refreshPanelText(void) {
    NSString *txt = buildReport();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gTextView) gTextView.text = txt;
    });
}

static void showPanel(void) {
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
        if (!window) window = UIApplication.sharedApplication.windows.firstObject;
        if (!window) return;

        CGFloat w = window.bounds.size.width - 20;
        CGFloat h = window.bounds.size.height - 40;
        UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(10, 20, w, h)];
        panel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.94];
        panel.layer.cornerRadius = 10;
        panel.clipsToBounds = YES;

        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(5, 5, w - 10, h - 75)];
        tv.backgroundColor = [UIColor clearColor];
        tv.textColor = [UIColor yellowColor];
        tv.font = [UIFont monospacedSystemFontOfSize:8 weight:UIFontWeightRegular];
        tv.text = buildReport();
        tv.editable = NO;
        [panel addSubview:tv];
        gTextView = tv;

        UIButton *refresh = [UIButton buttonWithType:UIButtonTypeSystem];
        refresh.frame = CGRectMake(15, h - 35, 70, 30);
        [refresh setTitle:@"刷新" forState:UIControlStateNormal];
        [refresh addTarget:panel action:@selector(refreshText) forControlEvents:UIControlEventTouchUpInside];
        [refresh addTarget:refresh action:@selector(refreshText) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:refresh];

        // 用关联/响应者方式处理刷新
        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.frame = CGRectMake(w - 70, h - 35, 60, 30);
        [close setTitle:@"关闭" forState:UIControlStateNormal];
        [close addTarget:panel action:@selector(removeFromSuperview) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:close];

        [window addSubview:panel];
    });
}

@interface RefreshProxy : NSObject
- (void)doRefresh;
@end
@implementation RefreshProxy
- (void)doRefresh {
    refreshPanelText();
}
@end

static void hookAV(void) {
    // AVURLAsset initWithURL:options:
    {
        Class c = NSClassFromString(@"AVURLAsset");
        SEL sel = NSSelectorFromString(@"initWithURL:options:");
        Method m = class_getInstanceMethod(c, sel);
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSURL *URL, NSDictionary *options) {
                addLog(@"AVURLAsset: %@", URL.absoluteString);
                return ((id(*)(id, SEL, NSURL *, NSDictionary *))orig)(self, sel, URL, options);
            }));
        }
        SEL sel2 = NSSelectorFromString(@"URLAssetWithURL:options:");
        Method m2 = class_getClassMethod(c, sel2);
        if (m2) {
            IMP orig2 = method_getImplementation(m2);
            method_setImplementation(m2, imp_implementationWithBlock(^id(id self, NSURL *URL, NSDictionary *options) {
                addLog(@"AVURLAsset +: %@", URL.absoluteString);
                return ((id(*)(id, SEL, NSURL *, NSDictionary *))orig2)(self, sel2, URL, options);
            }));
        }
    }
    // AVPlayerItem playerItemWithURL:
    {
        Class c = NSClassFromString(@"AVPlayerItem");
        SEL sel = NSSelectorFromString(@"playerItemWithURL:");
        Method m = class_getClassMethod(c, sel);
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSURL *URL) {
                addLog(@"AVPlayerItem +: %@", URL.absoluteString);
                return ((id(*)(id, SEL, NSURL *))orig)(self, sel, URL);
            }));
        }
        SEL sel2 = NSSelectorFromString(@"initWithURL:");
        Method m2 = class_getInstanceMethod(c, sel2);
        if (m2) {
            IMP orig2 = method_getImplementation(m2);
            method_setImplementation(m2, imp_implementationWithBlock(^id(id self, NSURL *URL) {
                addLog(@"AVPlayerItem init: %@", URL.absoluteString);
                return ((id(*)(id, SEL, NSURL *))orig2)(self, sel2, URL);
            }));
        }
    }
    // AVPlayer playerWithURL:
    {
        Class c = NSClassFromString(@"AVPlayer");
        SEL sel = NSSelectorFromString(@"playerWithURL:");
        Method m = class_getClassMethod(c, sel);
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSURL *URL) {
                addLog(@"AVPlayer +: %@", URL.absoluteString);
                return ((id(*)(id, SEL, NSURL *))orig)(self, sel, URL);
            }));
        }
        SEL sel2 = NSSelectorFromString(@"initWithURL:");
        Method m2 = class_getInstanceMethod(c, sel2);
        if (m2) {
            IMP orig2 = method_getImplementation(m2);
            method_setImplementation(m2, imp_implementationWithBlock(^id(id self, NSURL *URL) {
                addLog(@"AVPlayer init: %@", URL.absoluteString);
                return ((id(*)(id, SEL, NSURL *))orig2)(self, sel2, URL);
            }));
        }
    }
    // WKWebView
    {
        Class c = NSClassFromString(@"WKWebView");
        SEL sel = NSSelectorFromString(@"loadRequest:");
        Method m = class_getInstanceMethod(c, sel);
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSURLRequest *req) {
                addLog(@"WKWebView: %@", req.URL.absoluteString);
                return ((id(*)(id, SEL, NSURLRequest *))orig)(self, sel, req);
            }));
        }
    }
    // NSURLSession 兜底
    {
        Class c = NSClassFromString(@"NSURLSession");
        SEL sel = NSSelectorFromString(@"dataTaskWithRequest:completionHandler:");
        Method m = class_getInstanceMethod(c, sel);
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSURLRequest *req, id handler) {
                addLog(@"NSURLSession req: %@", req.URL.absoluteString);
                return ((id(*)(id, SEL, NSURLRequest *, id))orig)(self, sel, req, handler);
            }));
        }
    }
}

__attribute__((constructor))
static void initProbe(void) {
    @autoreleasepool {
        gLogs = [NSMutableArray array];
        hookAV();

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            showPanel();
        });
    }
}
