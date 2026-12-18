#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdint.h>

static NSString *gPath = nil;
static NSData *gData = nil;

static NSString *findPlayerInfoPath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = NSHomeDirectory();
    if (!home) return nil;

    NSString *docsData = [home stringByAppendingPathComponent:@"Documents/Data/Application"];
    NSArray *dirs = [fm contentsOfDirectoryAtPath:docsData error:nil];
    for (NSString *d in dirs) {
        NSString *base = [docsData stringByAppendingPathComponent:d];
        NSArray *sub = @[
            [base stringByAppendingPathComponent:@"Documents/save/player_info_p2f.xml"],
            [base stringByAppendingPathComponent:@"save/player_info_p2f.xml"]
        ];
        for (NSString *p in sub) {
            if ([fm fileExistsAtPath:p]) return p;
        }
    }
    return nil;
}

static double printableRatio(const uint8_t *buf, size_t len) {
    if (len == 0) return 0;
    size_t good = 0;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = buf[i];
        if ((c >= 0x20 && c <= 0x7E) || c == '\n' || c == '\r' || c == '\t') good++;
    }
    return (double)good / (double)len;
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

static NSString *hexDump(NSData *data, NSUInteger maxBytes) {
    const uint8_t *b = data.bytes;
    NSUInteger len = MIN(data.length, maxBytes);
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < len; i += 16) {
        [out appendFormat:@"%04lX: ", (unsigned long)i];
        for (NSUInteger j = 0; j < 16 && i + j < len; j++) {
            [out appendFormat:@"%02X ", b[i + j]];
        }
        [out appendString:@"\n"];
    }
    return out;
}

static NSString *decodeXor(const uint8_t *b, NSUInteger len, NSUInteger off, uint8_t key, uint8_t key2, BOOL two) {
    if (off >= len) return @"";
    NSUInteger n = MIN(len - off, (NSUInteger)200);
    uint8_t *tmp = malloc(n);
    for (NSUInteger i = 0; i < n; i++) {
        uint8_t k = two ? ((i % 2 == 0) ? key : key2) : key;
        tmp[i] = b[off + i] ^ k;
    }
    NSString *s = previewBytes(tmp, n);
    free(tmp);
    return s;
}

static NSString *decodeAdd(const uint8_t *b, NSUInteger len, NSUInteger off, uint8_t delta, BOOL sub) {
    if (off >= len) return @"";
    NSUInteger n = MIN(len - off, (NSUInteger)200);
    uint8_t *tmp = malloc(n);
    for (NSUInteger i = 0; i < n; i++) {
        tmp[i] = sub ? (uint8_t)(b[off + i] - delta) : (uint8_t)(b[off + i] + delta);
    }
    NSString *s = previewBytes(tmp, n);
    free(tmp);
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

__attribute__((constructor))
static void initDump(void) {
    @autoreleasepool {
        gPath = findPlayerInfoPath();
        if (gPath) gData = [NSData dataWithContentsOfFile:gPath];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{
            NSMutableString *out = [NSMutableString string];
            [out appendFormat:@"v7 HEX/DECODE\nPath: %@\nSize: %lu\n\nHEX:\n",
                gPath ?: @"(nil)", (unsigned long)gData.length];
            [out appendString:hexDump(gData, 192)];

            const uint8_t *b = gData.bytes;
            NSUInteger len = gData.length;
            NSMutableArray *cands = [NSMutableArray array];

            for (NSUInteger off = 0; off <= 20 && off < len; off++) {
                for (int key = 0; key < 256; key++) {
                    NSUInteger n = MIN(len - off, (NSUInteger)200);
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
                    if (ratio > 0.90 && hasLt && hasGt) {
                        NSString *pv = previewBytes(tmp, n);
                        [cands addObject:[NSString stringWithFormat:@"XOR off=%lu key=0x%02X ratio=%.2f\n%@", (unsigned long)off, key, ratio, pv]];
                    }
                    free(tmp);
                    if (cands.count > 60) break;
                }
                if (cands.count > 60) break;
            }

            // 尝试加减常量
            for (NSUInteger off = 0; off <= 16 && off < len && cands.count < 30; off++) {
                for (int d = 0; d < 256; d++) {
                    for (int mode = 0; mode < 2; mode++) {
                        NSUInteger n = MIN(len - off, (NSUInteger)200);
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
                        if (ratio > 0.90 && hasLt && hasGt) {
                            NSString *pv = previewBytes(tmp, n);
                            [cands addObject:[NSString stringWithFormat:@"%@ off=%lu d=0x%02X ratio=%.2f\n%@",
                                mode == 0 ? @"ADD" : @"SUB", (unsigned long)off, d, ratio, pv]];
                        }
                        free(tmp);
                        if (cands.count > 60) break;
                    }
                    if (cands.count > 60) break;
                }
            }

            [out appendFormat:@"\nCandidates (%lu):\n", (unsigned long)cands.count];
            for (NSString *c in cands) {
                if (out.length > 12000) break;
                [out appendFormat:@"%@\n---\n", c];
            }

            if (cands.count == 0) {
                // 把几组常见猜测直接打印
                [out appendString:@"\nNo simple XOR/ADD match. Try manual:\n"];
                for (int key = 0; key < 256 && key < 8; key++) {
                    // skip
                }
                [out appendFormat:@"off8 xor 0xAA: %@\n", decodeXor(b, len, 8, 0xAA, 0, NO)];
                [out appendFormat:@"off8 xor 0xAB: %@\n", decodeXor(b, len, 8, 0xAB, 0, NO)];
                [out appendFormat:@"off8 xor 0xFF: %@\n", decodeXor(b, len, 8, 0xFF, 0, NO)];
            }

            showPanel(out);
        });
    }
}
