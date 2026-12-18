#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdint.h>
#import <string.h>

static NSString *gPath = nil;
static NSString *gSourcePath = nil;
static NSString *gStatus = @"";
static NSString *gPreview = @"";
static NSInteger gReplaced = 0;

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
    return res;
}

static NSData *xorDecodePayload(NSData *data) {
    if (data.length <= 8) return nil;
    const uint8_t *src = (const uint8_t *)data.bytes + 8;
    NSUInteger len = data.length - 8;
    NSMutableData *out = [NSMutableData dataWithLength:len];
    uint8_t *dst = out.mutableBytes;
    for (NSUInteger i = 0; i < len; i++) dst[i] = src[i] ^ 0xFF;
    return out;
}

static NSData *xorEncodePayload(NSData *payload) {
    NSUInteger len = payload.length;
    NSMutableData *out = [NSMutableData dataWithLength:len + 8];
    memcpy(out.mutableBytes, "fbn_pack", 8);
    const uint8_t *src = payload.bytes;
    uint8_t *dst = (uint8_t *)out.mutableBytes + 8;
    for (NSUInteger i = 0; i < len; i++) dst[i] = src[i] ^ 0xFF;
    return out;
}

static NSString *patchPointMonets(NSString *xml, NSInteger *countOut) {
    NSError *err = nil;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"(<PointMonets[^>]*Value\\s*=\\s*\")(\\d+)(\")"
                             options:0
                               error:&err];
    if (!re) {
        if (countOut) *countOut = 0;
        return xml;
    }

    __block NSInteger count = 0;
    __block NSUInteger last = 0;
    NSMutableString *out = [NSMutableString string];

    [re enumerateMatchesInString:xml
                         options:0
                           range:NSMakeRange(0, xml.length)
                     usingBlock:^(NSTextCheckingResult * _Nullable result, NSMatchingFlags flags, BOOL * _Nonnull stop) {
        if (!result) return;
        NSRange full = result.range;
        [out appendString:[xml substringWithRange:NSMakeRange(last, full.location - last)]];
        NSString *prefix = [xml substringWithRange:[result rangeAtIndex:1]];
        NSString *suffix = [xml substringWithRange:[result rangeAtIndex:3]];
        [out appendFormat:@"%@999999%@", prefix, suffix];
        last = full.location + full.length;
        count++;
    }];

    if (last < xml.length) {
        [out appendString:[xml substringFromIndex:last]];
    }

    if (countOut) *countOut = count;
    return out;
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

static void runPatch(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = NSHomeDirectory();
    NSArray<NSString *> *files = findAllPlayerInfo(home);
    if (files.count == 0) {
        gPath = @"未找到 player_info_p2f.xml";
        gStatus = @"not found";
        return;
    }

    gPath = files.firstObject;
    NSString *bakPath = [gPath stringByAppendingString:@".bak_v9"];

    NSData *srcData = nil;
    if ([fm fileExistsAtPath:bakPath]) {
        srcData = [NSData dataWithContentsOfFile:bakPath];
        gSourcePath = bakPath;
    } else {
        srcData = [NSData dataWithContentsOfFile:gPath];
        gSourcePath = gPath;
    }

    if (!srcData || srcData.length <= 8) {
        gStatus = @"source too small";
        return;
    }

    const uint8_t *b = srcData.bytes;
    if (memcmp(b, "fbn_pack", 8) != 0) {
        gStatus = [NSString stringWithFormat:@"bad magic %02X %02X %02X %02X", b[0], b[1], b[2], b[3]];
        return;
    }

    NSData *decoded = xorDecodePayload(srcData);
    NSString *xml = [[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding];
    if (!xml) {
        gStatus = @"utf8 decode failed";
        return;
    }

    NSInteger count = 0;
    NSString *patched = patchPointMonets(xml, &count);
    gReplaced = count;

    if (count > 0) {
        NSData *patchedPayload = [patched dataUsingEncoding:NSUTF8StringEncoding];
        NSData *encoded = xorEncodePayload(patchedPayload);

        // 备份当前活动文件，避免再次改坏无法恢复
        if ([fm fileExistsAtPath:gPath]) {
            NSData *current = [NSData dataWithContentsOfFile:gPath];
            [current writeToFile:[gPath stringByAppendingString:@".bak_before_v10"] atomically:YES];
        }

        NSError *werr = nil;
        BOOL ok = [encoded writeToFile:gPath options:NSDataWritingAtomic error:&werr];
        gStatus = [NSString stringWithFormat:@"patched=%ld write=%d src=%@ err=%@",
                   (long)count, ok, bakPath.lastPathComponent, werr.localizedDescription ?: @"nil"];
        gPreview = patched.length > 1200 ? [patched substringToIndex:1200] : patched;
    } else {
        gStatus = @"decoded OK but PointMonets not found";
        gPreview = xml.length > 1200 ? [xml substringToIndex:1200] : xml;
    }
}

__attribute__((constructor))
static void initPatch(void) {
    @autoreleasepool {
        runPatch();

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *text = [NSString stringWithFormat:
                @"IAPBypass v10 (PointMonets only)\nTarget: %@\nSource: %@\nStatus: %@\nReplaced: %ld\n---\n%@",
                gPath ?: @"(nil)", gSourcePath ?: @"(nil)", gStatus ?: @"-", (long)gReplaced, gPreview ?: @""];
            showPanel(text);
        });
    }
}
