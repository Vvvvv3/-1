#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdint.h>
#import <string.h>

static NSString *gHome = nil;
static NSString *gPath = nil;
static NSString *gDecodedPreview = @"";
static NSInteger gReplacements = 0;
static NSString *gStatus = @"";

static NSArray<NSString *> *findAllPlayerInfo(NSString *home) {
    NSMutableArray<NSString *> *res = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSArray *direct = @[
        [home stringByAppendingPathComponent:@"Documents/save/player_info_p2f.xml"],
        [home stringByAppendingPathComponent:@"save/player_info_p2f.xml"],
        [home stringByAppendingPathComponent:@"Documents/player_info_p2f.xml"]
    ];
    for (NSString *p in direct) {
        if ([fm fileExistsAtPath:p] && ![res containsObject:p]) [res addObject:p];
    }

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
        tv.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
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

static NSData *xorDecode(NSData *data) {
    NSUInteger len = data.length - 8;
    const uint8_t *src = (const uint8_t *)data.bytes + 8;
    NSMutableData *out = [NSMutableData dataWithLength:len];
    uint8_t *dst = out.mutableBytes;
    for (NSUInteger i = 0; i < len; i++) dst[i] = src[i] ^ 0xFF;
    return out;
}

static NSData *xorEncode(NSData *data) {
    NSUInteger len = data.length;
    NSMutableData *out = [NSMutableData dataWithLength:len + 8];
    memcpy(out.mutableBytes, "fbn_pack", 8);
    const uint8_t *src = data.bytes;
    uint8_t *dst = (uint8_t *)out.mutableBytes + 8;
    for (NSUInteger i = 0; i < len; i++) dst[i] = src[i] ^ 0xFF;
    return out;
}

static NSString *patchXML(NSString *xml, NSInteger *countOut) {
    NSError *err = nil;
    // 匹配标签名含 Point/Money/Coin/Hint/Balance/Credit/Wallet/Cash 的 Value="数字"
    NSString *pattern = @"(<[^>]*(?:Point|Money|Coin|Hint|Balance|Credit|Wallet|Cash)[^>]*?Value\\s*=\\s*\")(\\d+)(\")";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                        options:NSRegularExpressionCaseInsensitive
                                                                          error:&err];
    if (!re) {
        if (countOut) *countOut = 0;
        return xml;
    }
    NSInteger n = [re numberOfMatchesInString:xml options:0 range:NSMakeRange(0, xml.length)];
    NSMutableString *out = [xml mutableCopy];
    if (n > 0) {
        [re replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:@"${1}999999${3}"];
    }
    if (countOut) *countOut = n;
    return out;
}

static void runPatch(void) {
    gHome = NSHomeDirectory();
    NSArray<NSString *> *files = findAllPlayerInfo(gHome);
    if (files.count == 0) {
        gPath = @"未找到 player_info_p2f.xml";
        gStatus = @"not found";
        gDecodedPreview = @"";
        return;
    }

    gPath = files.firstObject;
    NSData *data = [NSData dataWithContentsOfFile:gPath];
    if (!data || data.length <= 8) {
        gStatus = @"file too small";
        return;
    }

    const uint8_t *b = data.bytes;
    if (memcmp(b, "fbn_pack", 8) != 0) {
        gStatus = [NSString stringWithFormat:@"bad magic: %02X %02X %02X %02X", b[0], b[1], b[2], b[3]];
        return;
    }

    NSData *decoded = xorDecode(data);
    NSString *xml = [[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding];
    if (!xml) {
        gStatus = @"utf8 decode failed";
        return;
    }

    NSInteger count = 0;
    NSString *patched = patchXML(xml, &count);
    gReplacements = count;

    if (patched.length > 1000) {
        gDecodedPreview = [patched substringToIndex:1000];
    } else {
        gDecodedPreview = patched ?: @"";
    }

    if (count > 0) {
        NSData *patchedData = [patched dataUsingEncoding:NSUTF8StringEncoding];
        NSData *encoded = xorEncode(patchedData);

        NSString *bakPath = [gPath stringByAppendingString:@".bak_v9"];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:bakPath]) {
            [data writeToFile:bakPath atomically:YES];
        }

        NSError *werr = nil;
        BOOL ok = [encoded writeToFile:gPath options:NSDataWritingAtomic error:&werr];
        gStatus = [NSString stringWithFormat:@"patched %ld, write=%d err=%@", (long)count, ok, werr.localizedDescription ?: @"nil"];
    } else {
        gStatus = @"decoded OK but 0 replacement (not written)";
    }
}

__attribute__((constructor))
static void initPatch(void) {
    @autoreleasepool {
        runPatch();

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *panel = [NSString stringWithFormat:
                @"IAPBypass v9 (XOR-FF Patch)\nPath: %@\nStatus: %@\nReplacements: %ld\n---\n%@",
                gPath ?: @"(nil)", gStatus ?: @"-", (long)gReplacements, gDecodedPreview ?: @""];
            showPanel(panel);
        });
    }
}
