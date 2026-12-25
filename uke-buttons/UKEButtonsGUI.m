// UKEButtons — usage window shown when the user opens UKEButtons.app from Finder.
// The background daemon (UKEButtonsDaemon) is started separately by launchd.
#import <Cocoa/Cocoa.h>

@interface UKEUsageWindow : NSWindow
@end
@implementation UKEUsageWindow
- (void)cancelOperation:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}
@end

@interface UKEAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (strong) UKEUsageWindow *window;
@end

@implementation UKEAppDelegate

- (NSTextField *)labelWithAttributedString:(NSAttributedString *)text selectable:(BOOL)selectable {
    NSTextField *label = [NSTextField wrappingLabelWithString:@""];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.attributedStringValue = text;
    label.selectable = selectable;
    label.maximumNumberOfLines = 0;
    label.drawsBackground = NO;
    label.bordered = NO;
    return label;
}

- (void)buildMenu {
    NSMenu *mainMenu = [[NSMenu alloc] init];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"退出 UKE Buttons" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [mainMenu addItem:appItem];
    NSApp.mainMenu = mainMenu;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSNumber *isDefaultLaunch = notification.userInfo[NSApplicationLaunchIsDefaultLaunchKey];
    if (isDefaultLaunch && !isDefaultLaunch.boolValue) {
        // Session restoration / automatic reopen at login: stay silent.  The
        // window is only shown when the user explicitly opens the app.
        [NSApp terminate:nil];
        return;
    }
    [self buildMenu];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"NSQuitAlwaysKeepsWindows"];

    const CGFloat width = 620;
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, width, 620)];
    content.wantsLayer = YES;

    UKEUsageWindow *window = [[UKEUsageWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, width, 620)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.title = @"UKE Buttons 使用说明";
    window.restorable = NO;
    window.releasedWhenClosed = NO;
    window.delegate = self;
    window.contentView = content;
    window.backgroundColor = [NSColor windowBackgroundColor];
    self.window = window;

    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 14;
    stack.edgeInsets = NSEdgeInsetsMake(26, 28, 22, 28);
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
    ]];

    // Header: app icon + title/subtitle.
    NSImageView *iconView = [[NSImageView alloc] init];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.image = [NSApp applicationIconImage];
    iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    [NSLayoutConstraint activateConstraints:@[
        [iconView.widthAnchor constraintEqualToConstant:84],
        [iconView.heightAnchor constraintEqualToConstant:84],
    ]];

    NSTextField *title = [NSTextField labelWithString:@"UKE Buttons"];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = [NSFont systemFontOfSize:26 weight:NSFontWeightBold];
    NSTextField *subtitle = [NSTextField labelWithString:@"小米平板 7 · 电源键 / 音量键增强"];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    subtitle.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
    subtitle.textColor = [NSColor secondaryLabelColor];

    NSStackView *titleStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    titleStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    titleStack.alignment = NSLayoutAttributeLeading;
    titleStack.spacing = 4;
    titleStack.translatesAutoresizingMaskIntoConstraints = NO;
    [titleStack addArrangedSubview:title];
    [titleStack addArrangedSubview:subtitle];

    NSStackView *header = [[NSStackView alloc] initWithFrame:NSZeroRect];
    header.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    header.alignment = NSLayoutAttributeCenterY;
    header.spacing = 16;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [header addArrangedSubview:iconView];
    [header addArrangedSubview:titleStack];
    [stack addArrangedSubview:header];

    NSBox *separator = [[NSBox alloc] initWithFrame:NSZeroRect];
    separator.boxType = NSBoxSeparator;
    separator.translatesAutoresizingMaskIntoConstraints = NO;
    [separator.widthAnchor constraintEqualToConstant:564].active = YES;
    [stack addArrangedSubview:separator];

    // Shortcut list.
    NSMutableParagraphStyle *bodyStyle = [[NSMutableParagraphStyle alloc] init];
    bodyStyle.paragraphSpacing = 9;
    bodyStyle.lineSpacing = 3;
    NSFont *keyFont = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    NSFont *descFont = [NSFont systemFontOfSize:14 weight:NSFontWeightRegular];
    NSColor *keyColor = [NSColor controlAccentColor];
    NSColor *descColor = [NSColor labelColor];
    NSMutableAttributedString *body = [[NSMutableAttributedString alloc] init];

    NSArray<NSArray<NSString *> *> *rows = @[
        @[@"双击电源键", @"打开系统截图工具（Shift-Command-5）"],
        @[@"三击电源键", @"切换静音 / 恢复音量"],
        @[@"电源键 + 音量减", @"全屏截图（等同 Shift-Command-3，按系统截屏设置保存或复制）"],
        @[@"电源键 + 音量加", @"开关屏幕键盘"],
        @[@"单击电源键", @"休眠（约 0.3 秒判定双击 / 三击）"],
        @[@"长按电源键", @"系统电源菜单"],
        @[@"单按音量键", @"正常调节音量（约 0.1 秒防误触缓冲）"],
    ];
    for (NSUInteger i = 0; i < rows.count; i++) {
        NSString *key = rows[i][0];
        NSString *desc = rows[i][1];
        [body appendAttributedString:[[NSAttributedString alloc] initWithString:key
            attributes:@{NSFontAttributeName: keyFont, NSForegroundColorAttributeName: keyColor,
                         NSParagraphStyleAttributeName: bodyStyle}]];
        [body appendAttributedString:[[NSAttributedString alloc] initWithString:@"　"
            attributes:@{NSFontAttributeName: descFont, NSForegroundColorAttributeName: descColor,
                         NSParagraphStyleAttributeName: bodyStyle}]];
        [body appendAttributedString:[[NSAttributedString alloc] initWithString:desc
            attributes:@{NSFontAttributeName: descFont, NSForegroundColorAttributeName: descColor,
                         NSParagraphStyleAttributeName: bodyStyle}]];
        if (i + 1 < rows.count) {
            [body appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"
                attributes:@{NSFontAttributeName: descFont, NSParagraphStyleAttributeName: bodyStyle}]];
        }
    }
    NSTextField *bodyLabel = [self labelWithAttributedString:body selectable:YES];
    bodyLabel.preferredMaxLayoutWidth = 560;
    [bodyLabel.widthAnchor constraintEqualToConstant:560].active = YES;
    [stack addArrangedSubview:bodyLabel];

    // Notes.
    NSMutableParagraphStyle *noteStyle = [[NSMutableParagraphStyle alloc] init];
    noteStyle.paragraphSpacing = 6;
    noteStyle.lineSpacing = 2;
    NSFont *noteFont = [NSFont systemFontOfSize:12.5 weight:NSFontWeightRegular];
    NSColor *noteColor = [NSColor secondaryLabelColor];
    NSMutableAttributedString *notes = [[NSMutableAttributedString alloc] init];
    NSArray<NSString *> *noteLines = @[
        @"后台按键守护由系统 LaunchAgent 自动运行，无需保持本窗口打开。",
        @"关闭本窗口（或按 Esc）会彻底退出本窗口程序，不会留下 Dock 图标、菜单栏图标或后台界面，也不影响后台守护。",
        @"首次使用“电源键 + 音量减”全屏截图时，如果系统请求屏幕录制权限，请允许 UKE Buttons / UKEButtonsDaemon 后重试。",
    ];
    for (NSUInteger i = 0; i < noteLines.count; i++) {
        [notes appendAttributedString:[[NSAttributedString alloc] initWithString:noteLines[i]
            attributes:@{NSFontAttributeName: noteFont, NSForegroundColorAttributeName: noteColor,
                         NSParagraphStyleAttributeName: noteStyle}]];
        if (i + 1 < noteLines.count) {
            [notes appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"
                attributes:@{NSFontAttributeName: noteFont, NSParagraphStyleAttributeName: noteStyle}]];
        }
    }
    NSTextField *noteLabel = [self labelWithAttributedString:notes selectable:NO];
    noteLabel.preferredMaxLayoutWidth = 560;
    [noteLabel.widthAnchor constraintEqualToConstant:560].active = YES;
    [stack addArrangedSubview:noteLabel];

    // Let Auto Layout compute the window height from the stack.
    [content layoutSubtreeIfNeeded];
    CGFloat neededHeight = stack.fittingSize.height;
    if (neededHeight < 200) neededHeight = 560;
    [content setFrameSize:NSMakeSize(width, neededHeight)];
    [window setContentSize:NSMakeSize(width, neededHeight)];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activate];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    [NSApp terminate:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag) [self.window makeKeyAndOrderFront:nil];
    return YES;
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app {
    (void)app;
    return NO;
}

- (BOOL)application:(NSApplication *)application shouldSaveSecureApplicationState:(NSCoder *)coder {
    (void)application; (void)coder;
    return NO;
}

- (BOOL)application:(NSApplication *)application shouldRestoreSecureApplicationState:(NSCoder *)coder {
    (void)application; (void)coder;
    return NO;
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        (void)argc; (void)argv;
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        UKEAppDelegate *delegate = [[UKEAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}