#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sqlite3.h>
#import <stdio.h>

static NSMutableArray<NSString *> *gLogs = nil;

static void addLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    @synchronized (gLogs) {
        if (gLogs.count > 120) [gLogs removeObjectAtIndex:0];
        [gLogs addObject:s];
    }
    NSLog(@"[JavDBProbe] %@", s);
}

static void showPanel(NSString *text) {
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

        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(5, 5, w - 10, h - 40)];
        tv.backgroundColor = [UIColor clearColor];
        tv.textColor = [UIColor yellowColor];
        tv.font = [UIFont monospacedSystemFontOfSize:8 weight:UIFontWeightRegular];
        tv.text = text;
        tv.editable = NO;
        [panel addSubview:tv];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.frame = CGRectMake(w - 70, h - 35, 60, 30);
        [close setTitle:@"关闭" forState:UIControlStateNormal];
        [close addTarget:panel action:@selector(removeFromSuperview) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:close];
        [window addSubview:panel];
    });
}

static void dumpPrefs(NSMutableString *out) {
    NSString *home = NSHomeDirectory();
    NSString *prefDir = [home stringByAppendingPathComponent:@"Library/Preferences"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *files = [fm contentsOfDirectoryAtPath:prefDir error:nil];
    [out appendString:@"\n--- Preferences ---\n"];
    for (NSString *f in files) {
        if (![f hasSuffix:@".plist"]) continue;
        NSString *full = [prefDir stringByAppendingPathComponent:f];
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:full];
        [out appendFormat:@"%@: %lu keys\n", f, (unsigned long)d.count];
        int n = 0;
        for (id k in d.allKeys) {
            NSString *ks = [k description];
            NSString *vs = [[d objectForKey:k] description];
            if (ks.length > 80) ks = [ks substringToIndex:80];
            if (vs.length > 120) vs = [vs substringToIndex:120];
            [out appendFormat:@"  %@ = %@\n", ks, vs];
            if (++n > 35) { [out appendString:@"  ...\n"]; break; }
        }
    }
}

static void dumpSQLite(NSMutableString *out) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = NSHomeDirectory();
    NSArray *dirs = @[@"Documents", @"Library/Application Support", @"Library"];
    for (NSString *d in dirs) {
        NSString *dirPath = [home stringByAppendingPathComponent:d];
        NSArray *files = [fm contentsOfDirectoryAtPath:dirPath error:nil];
        for (NSString *f in files) {
            NSString *low = f.lowercaseString;
            if (!([low hasSuffix:@".db"] || [low hasSuffix:@".sqlite"] || [low hasSuffix:@".sqlite3"] || [low containsString:@"database"])) continue;
            NSString *dbPath = [dirPath stringByAppendingPathComponent:f];
            [out appendFormat:@"\nDB: %@\n", dbPath];
            sqlite3 *db = NULL;
            if (sqlite3_open([dbPath UTF8String], &db) == SQLITE_OK) {
                sqlite3_stmt *stmt = NULL;
                if (sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table'", -1, &stmt, NULL) == SQLITE_OK) {
                    while (sqlite3_step(stmt) == SQLITE_ROW) {
                        const char *tname = (const char *)sqlite3_column_text(stmt, 0);
                        if (!tname) continue;
                        [out appendFormat:@" table: %s\n", tname];
                        NSString *q = [NSString stringWithFormat:@"SELECT * FROM \"%s\" LIMIT 10", tname];
                        sqlite3_stmt *s2 = NULL;
                        if (sqlite3_prepare_v2(db, q.UTF8String, -1, &s2, NULL) == SQLITE_OK) {
                            int cols = sqlite3_column_count(s2);
                            while (sqlite3_step(s2) == SQLITE_ROW) {
                                NSMutableString *row = [NSMutableString string];
                                for (int i = 0; i < cols; i++) {
                                    const char *cn = sqlite3_column_name(s2, i);
                                    const char *cv = (const char *)sqlite3_column_text(s2, i);
                                    [row appendFormat:@"%s=%.40s ", cn ?: "?", cv ?: "NULL"];
                                }
                                if (row.length > 160) {
                                    row = [[row substringToIndex:160] mutableCopy];
                                }
                                [out appendFormat:@"   %@\n", row];
                            }
                            sqlite3_finalize(s2);
                        }
                    }
                }
                sqlite3_finalize(stmt);
                sqlite3_close(db);
            }
        }
    }
}

static void scanBinaryStrings(NSMutableString *out) {
    NSArray *kws = @[@"vip", @"is_vip", @"isVip", @"expire", @"premium", @"member",
                     @"order", @"purchase", @"subscribe", @"api/", @"m3u8", @"play",
                     @"download", @"token", @"user", @"auth", @"level", @"svip"];
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    NSArray *targets = @[
        [bundle stringByAppendingPathComponent:@"Frameworks/App.framework/App"],
        [bundle stringByAppendingPathComponent:@"Runner"]
    ];
    for (NSString *path in targets) {
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) continue;
        [out appendFormat:@"\nScan: %@ (%lu bytes)\n", path.lastPathComponent, (unsigned long)data.length];
        const uint8_t *b = data.bytes;
        NSUInteger len = data.length;
        NSMutableArray *found = [NSMutableArray array];
        NSUInteger i = 0;
        while (i < len && found.count < 50) {
            if (b[i] >= 0x20 && b[i] <= 0x7E) {
                NSUInteger j = i;
                while (j < len && b[j] >= 0x20 && b[j] <= 0x7E && (j - i) < 160) j++;
                if (j - i >= 4) {
                    NSString *s = [[NSString alloc] initWithBytes:b + i length:j - i encoding:NSASCIIStringEncoding];
                    NSString *low = s.lowercaseString;
                    for (NSString *k in kws) {
                        if ([low containsString:k]) {
                            if (![found containsObject:s]) [found addObject:s];
                            break;
                        }
                    }
                }
                i = j;
            } else {
                i++;
            }
        }
        for (NSString *s in found) {
            NSString *trimmed = s.length > 140 ? [s substringToIndex:140] : s;
            [out appendFormat:@"  %@\n", trimmed];
        }
    }
}

static void hookAVAndWeb(void) {
    Class avAsset = NSClassFromString(@"AVURLAsset");
    SEL initSel = NSSelectorFromString(@"initWithURL:options:");
    Method m = class_getInstanceMethod(avAsset, initSel);
    if (m) {
        IMP orig = method_getImplementation(m);
        IMP newImp = imp_implementationWithBlock(^id(id self, NSURL *URL, NSDictionary *options) {
            addLog(@"AVURLAsset URL: %@", URL.absoluteString);
            return ((id(*)(id, SEL, NSURL *, NSDictionary *))orig)(self, initSel, URL, options);
        });
        method_setImplementation(m, newImp);
    }

    Class wk = NSClassFromString(@"WKWebView");
    SEL loadSel = NSSelectorFromString(@"loadRequest:");
    Method wm = class_getInstanceMethod(wk, loadSel);
    if (wm) {
        IMP orig = method_getImplementation(wm);
        IMP newImp = imp_implementationWithBlock(^id(id self, NSURLRequest *req) {
            addLog(@"WKWebView URL: %@", req.URL.absoluteString);
            return ((id(*)(id, SEL, NSURLRequest *))orig)(self, loadSel, req);
        });
        method_setImplementation(wm, newImp);
    }
}

__attribute__((constructor))
static void initProbe(void) {
    @autoreleasepool {
        gLogs = [NSMutableArray array];
        hookAVAndWeb();

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
            NSMutableString *out = [NSMutableString string];
            [out appendFormat:@"JavDB Flutter Probe\nOS: %@\nBundle: %@\n\n",
                NSProcessInfo.processInfo.operatingSystemVersionString,
                NSBundle.mainBundle.bundleIdentifier];

            dumpPrefs(out);
            dumpSQLite(out);
            scanBinaryStrings(out);

            [out appendString:@"\n--- Runtime URLs ---\n"];
            @synchronized (gLogs) {
                for (NSString *l in gLogs) [out appendFormat:@"%@\n", l];
            }

            if (out.length > 16000) out = [[out substringToIndex:16000] mutableCopy];
            showPanel(out);
        });
    }
}
