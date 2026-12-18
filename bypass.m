#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdint.h>
#import <stdlib.h>

static NSString *gHome = nil;
static NSArray<NSString *> *gFoundFiles = nil;
static NSData *gFileData = nil;

static NSString *findFirstDirect(NSString *home) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *direct = @[
        [home stringByAppendingPathComponent:@"Documents/save/player_info_p2f.xml"],
        [home stringByAppendingPathComponent:@"save/player_info_p2f.xml"],
        [home stringByAppendingPathComponent:@"Documents/player_info_p2f.xml"]
    ];
    for (NSString *p in direct) {
        if ([fm fileExistsAtPath:p]) return p;
    }
    return nil;
}

static NSArray<NSString *> *findAllPlayerInfo(NSString *home) {
    NSMutableArray<NSString *> *res = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSString *direct = findFirstDirect(home);
    if (direct) [res addObject:direct];

    NSString *docsData = [home stringByAppendingPathComponent:@"Documents/Data/Application"];
    NSArray *dirs = [fm contentsOfDirectoryAtPath:docsData error:nil];
    for (NSString *d in dirs) {
        NSString *base = [docsData stringByAppendingPathComponent:d];
        NSArray *sub = @[
            [base stringByAppendingPathComponent:@"Documents/save/player_info_p2f.xml"],
            [base stringByAppendingPathComponent:@"save/player_info_p2f.xml"]
        ];
        for (NSString *p in sub) {
            if ([fm fileExistsAtPath:p] && ![res containsObject:p]) [res addObject:p];
        }
    }

    if (res.count == 0) {
        NSDirectoryEnumerator *en = [fm enumeratorAtPath:home];
        NSString *rel = nil;
        int count = 0;
        while ((rel = [en nextObject]) && count < 20000) {
            count++;
            if ([rel.lastPathComponent isEqualToString:@"player_info_p2f.xml"]) {
                NSString *full = [home stringByAppendingPathComponent:rel];
                if ([fm fileExistsAtPath:full] && ![res containsObject:full]) [res addObject:full];
            }
        }
    }
    return res;
}

static NSString *hexDump(const uint8_t *b, NSUInteger len, NSUInteger maxLen) {
    NSUInteger n = MIN(len, maxLen);
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i += 16) {
        [out appendFormat:@"%04lX: ", (unsigned long)i];
        for (NSUInteger j = 0; j < 16 && i + j < n; j++) {
            [out appendFormat:@"%02X ", b[i + j]];
        }
        [out appendString:@"\n"];
    }
    return out;
}

static NSString *previewBytes(const uint8_t *buf, size_t len) {
    size_t n = MIN(len, (size_t)120);
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; i < n; i++) {
        uint8_t c = buf[i];
        if (c >= 0x20 && c <= 0x7E) [s appendFormat:@"%c", c];
        else if (c == '\n') [s appendString:@"\\n"];
        else if (c == '\r') [s appendString:@"\\r"];
        else if (c == '\t') [s appendString:@"\\t"];
        else [s appendFormat:@"·"];
    }
    return s;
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
        panel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.93];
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

static void buildAndShow(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"v8 Search/Hex\nHome: %@\n", gHome ?: @"(nil)"];
    [out appendFormat:@"Found: %lu\n", (unsigned long)gFoundFiles.count];
    for (NSString *p in gFoundFiles) {
        [out appendFormat:@"- %@\n", p];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *target = nil;
    for (NSString *p in gFoundFiles) {
        if ([fm fileExistsAtPath:p]) { target = p; break; }
    }

    if (!target) {
        [out appendString:@"\n(no player_info_p2f.xml found)\n"];
        showPanel(out);
        return;
    }

    NSData *data = [NSData dataWithContentsOfFile:target];
    const uint8_t *b = data.bytes;
    NSUInteger len = data.length;
    [out appendFormat:@"\nTarget: %@\nSize: %lu\n\nHEX:\n", target, (unsigned long)len];
    [out appendString:hexDump(b, len, 320)];

    [out appendString:@"\nRAW preview:\n"];
    [out appendString:previewBytes(b, len)];
    [out appendString:@"\n\nXOR/ADD candidates:\n"];

    int found = 0;
    for (NSUInteger off = 0; off <= 24 && off < len && found < 20; off++) {
        for (int key = 0; key < 256 && found < 20; key++) {
            NSUInteger n = MIN(len - off, (NSUInteger)128);
            uint8_t *tmp = malloc(n);
            size_t good = 0;
            BOOL hasLt = NO, hasGt = NO;
            for (NSUInteger i = 0; i < n; i++) {
                tmp[i] = b[off + i] ^ (uint8_t)key;
                uint8_t c = tmp[i];
                if ((c >= 0x20 && c <= 0x7E) || c == '\n' || c == '\r' || c == '\t') good++;
                if (c == '<') hasLt = YES;
                if (c == '>') hasGt = YES;
            }
            double ratio = (double)good / (double)n;
            if (ratio > 0.92 && hasLt && hasGt) {
                [out appendFormat:@"XOR off=%lu key=0x%02X ratio=%.2f: %@\n",
                    (unsigned long)off, key, ratio, previewBytes(tmp, n)];
                found++;
            }
            free(tmp);
        }
    }

    for (NSUInteger off = 0; off <= 20 && off < len && found < 30; off++) {
        for (int d = 0; d < 256 && found < 30; d++) {
            for (int mode = 0; mode < 2 && found < 30; mode++) {
                NSUInteger n = MIN(len - off, (NSUInteger)128);
                uint8_t *tmp = malloc(n);
                size_t good = 0;
                BOOL hasLt = NO, hasGt = NO;
                for (NSUInteger i = 0; i < n; i++) {
                    tmp[i] = mode == 0 ? (uint8_t)(b[off + i] + d) : (uint8_t)(b[off + i] - d);
                    uint8_t c = tmp[i];
                    if ((c >= 0x20 && c <= 0x7E) || c == '\n' || c == '\r' || c == '\t') good++;
                    if (c == '<') hasLt = YES;
                    if (c == '>') hasGt = YES;
                }
                double ratio = (double)good / (double)n;
                if (ratio > 0.92 && hasLt && hasGt) {
                    [out appendFormat:@"%@ off=%lu d=0x%02X ratio=%.2f: %@\n",
                        mode == 0 ? @"ADD" : @"SUB", (unsigned long)off, d, ratio, previewBytes(tmp, n)];
                    found++;
                }
                free(tmp);
            }
        }
    }

    if (found == 0) {
        [out appendString:@"(none)\n"];
    }

    if (out.length > 14000) {
        out = [[out substringToIndex:14000] mutableCopy];
    }
    showPanel(out);
}

__attribute__((constructor))
static void initSearch(void) {
    @autoreleasepool {
        gHome = NSHomeDirectory();
        gFoundFiles = findAllPlayerInfo(gHome);
        if (gFoundFiles.count > 0) {
            gFileData = [NSData dataWithContentsOfFile:gFoundFiles.firstObject];
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
            if (gFoundFiles.count == 0) {
                gFoundFiles = findAllPlayerInfo(gHome);
            }
            buildAndShow();
        });

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
            if (gFoundFiles.count == 0) {
                gFoundFiles = findAllPlayerInfo(gHome);
                if (gFoundFiles.count > 0) buildAndShow();
            }
        });
    }
}
