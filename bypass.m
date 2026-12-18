#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

static NSString *gPath = nil;
static NSString *gContent = nil;
static NSUInteger gFileSize = 0;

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

    NSArray *direct = @[
        [home stringByAppendingPathComponent:@"Documents/save/player_info_p2f.xml"],
        [home stringByAppendingPathComponent:@"save/player_info_p2f.xml"]
    ];
    for (NSString *p in direct) {
        if ([fm fileExistsAtPath:p]) return p;
    }
    return nil;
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
        panel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.92];
        panel.layer.cornerRadius = 10;
        panel.clipsToBounds = YES;

        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(5, 5, w - 10, h - 40)];
        tv.backgroundColor = [UIColor clearColor];
        tv.textColor = [UIColor yellowColor];
        tv.font = [UIFont systemFontOfSize:10];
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
        if (gPath) {
            NSData *data = [NSData dataWithContentsOfFile:gPath];
            gFileSize = data.length;
            NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!s) s = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
            if (!s) s = [[NSString alloc] initWithData:data encoding:NSUTF16StringEncoding];
            if (!s) s = @"(无法解码)";
            if (s.length > 3000) s = [s substringToIndex:3000];
            gContent = s;
        } else {
            gPath = @"未找到 player_info_p2f.xml";
            gContent = @"";
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *header = [NSString stringWithFormat:@"v6 Dump\nPath: %@\nSize: %lu\n---\n", gPath, (unsigned long)gFileSize];
            showPanel([header stringByAppendingString:gContent ?: @""]);
        });
    }
}
