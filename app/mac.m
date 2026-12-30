// The parts of the app that macOS only offers to Objective-C: windows, menus and the web view.
// Choices about where pages go are made in onshape.blood.
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

uint32_t ons_place(const uint8_t *host, size_t len, bool clicked, bool new_window, bool sized);
bool ons_is_cad(const uint8_t *host, size_t len);

enum { HERE, NEW_TAB, BROWSER };

static uint32_t place(NSURL *url, bool clicked, bool new_window, bool sized) {
    NSString *host = url.host.lowercaseString ?: @"";
    return ons_place((const uint8_t *)host.UTF8String, strlen(host.UTF8String), clicked, new_window, sized);
}

static bool is_cad(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    return [url.scheme isEqual:@"https"] && ons_is_cad((const uint8_t *)host.UTF8String, strlen(host.UTF8String));
}

static bool is_web(NSURL *url) { return [@[ @"http", @"https" ] containsObject:url.scheme.lowercaseString ?: @""]; }

static NSString *text(const uint8_t *s, size_t n) {
    return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding];
}

// One tab: a window whose whole content is a web view.
@interface Page : NSObject <NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate>
@property NSWindow *window;
@property WKWebView *web;
@property NSURL *waiting; // Restored tabs load when first shown.
@property NSMapTable<WKDownload *, NSURL *> *saving;
@end

@interface App : NSObject <NSApplicationDelegate>
@property NSURL *home;
@property uint64_t cacheLimit;
@property NSMutableArray<Page *> *pages;
@property WKWebViewConfiguration *config;
@end

static App *app;

// The color along the top edge of the page. Not public, so it is only used where it exists.
static NSString *const TOP_COLOR = @"_sampledPageTopColor";

@implementation Page

- (instancetype)initWithConfig:(WKWebViewConfiguration *)config {
    self = [super init];
    _saving = [NSMapTable strongToStrongObjectsMapTable];
    _web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1440, 900) configuration:config];
    _web.navigationDelegate = self;
    _web.UIDelegate = self;
    _window = [[NSWindow alloc] initWithContentRect:_web.frame
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.releasedWhenClosed = NO;
    _window.restorable = NO;
    _window.tabbingMode = NSWindowTabbingModePreferred;
    _window.tabbingIdentifier = @"page";
    _window.minSize = NSMakeSize(800, 500);
    _window.contentView = _web;
    _window.delegate = self;
    _window.title = @"Onshape"; // Named in tabs and the Window menu, but not across the top.
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    _window.backgroundColor = NSColor.whiteColor;
    [_window center];
    [_window setFrameUsingName:@"Main"];
    [_web addObserver:self forKeyPath:@"title" options:0 context:NULL];
    if ([_web respondsToSelector:NSSelectorFromString(TOP_COLOR)]) [_web addObserver:self forKeyPath:TOP_COLOR options:0 context:NULL];
    [app.pages addObject:self];
    return self;
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    (void)path, (void)object, (void)change, (void)context;
    if (_web.title.length) _window.title = _web.title;
    // The strip behind the window buttons takes the color of the top of the page.
    NSColor *top = [_web respondsToSelector:NSSelectorFromString(TOP_COLOR)] ? [_web valueForKey:TOP_COLOR] : nil;
    _window.backgroundColor = top ?: _web.underPageBackgroundColor;
}

- (void)load:(NSURL *)url { [_web loadRequest:[NSURLRequest requestWithURL:url]]; }

- (void)windowDidBecomeKey:(NSNotification *)n {
    (void)n;
    if (_waiting) [self load:_waiting];
    _waiting = nil;
    [_window makeFirstResponder:_web];
}

- (void)windowDidResize:(NSNotification *)n { (void)n; [_window saveFrameUsingName:@"Main"]; }
- (void)windowDidMove:(NSNotification *)n { (void)n; [_window saveFrameUsingName:@"Main"]; }

- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [_web removeObserver:self forKeyPath:@"title"];
    if ([_web respondsToSelector:NSSelectorFromString(TOP_COLOR)]) [_web removeObserver:self forKeyPath:TOP_COLOR];
    [_web stopLoading];
    [app.pages removeObject:self];
}

- (void)newWindowForTab:(id)sender {
    (void)sender;
    Page *page = [[Page alloc] initWithConfig:app.config];
    [page load:app.home];
    [self addTab:page];
}

- (void)addTab:(Page *)page {
    [_window addTabbedWindow:page.window ordered:NSWindowAbove];
    [page.window makeKeyAndOrderFront:nil];
}

- (void)reloadPage:(id)s { (void)s; _web.URL ? [_web reload] : [self load:app.home]; }
- (void)goBack:(id)s { [_web goBack:s]; }
- (void)goForward:(id)s { [_web goForward:s]; }
- (void)zoomIn:(id)s { (void)s; _web.pageZoom = MIN(_web.pageZoom * 1.1, 3); }
- (void)zoomOut:(id)s { (void)s; _web.pageZoom = MAX(_web.pageZoom / 1.1, 0.5); }
- (void)zoomReset:(id)s { (void)s; _web.pageZoom = 1; }
- (void)openInBrowser:(id)s { (void)s; if (_web.URL) [NSWorkspace.sharedWorkspace openURL:_web.URL]; }

- (void)copyLink:(id)s {
    (void)s;
    if (!_web.URL) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:@[ _web.URL ]];
}

// Pages

- (void)webView:(WKWebView *)web decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    (void)web;
    NSURL *url = action.request.URL;
    if (action.shouldPerformDownload) return decide(WKNavigationActionPolicyDownload);
    // New windows are placed by createWebView below, and frames are the page's own business.
    if (!action.targetFrame.isMainFrame) return decide(WKNavigationActionPolicyAllow);
    bool clicked = action.navigationType == WKNavigationTypeLinkActivated;
    bool other_app = !is_web(url) && ![@[ @"about", @"blob", @"data" ] containsObject:url.scheme ?: @""];
    if (other_app || place(url, clicked, false, false) == BROWSER) {
        if (clicked) [NSWorkspace.sharedWorkspace openURL:url];
        return decide(WKNavigationActionPolicyCancel);
    }
    decide(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)web decidePolicyForNavigationResponse:(WKNavigationResponse *)response decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    (void)web;
    NSString *how = nil;
    if ([response.response isKindOfClass:NSHTTPURLResponse.class]) how = [(NSHTTPURLResponse *)response.response valueForHTTPHeaderField:@"Content-Disposition"];
    bool attached = [how.lowercaseString hasPrefix:@"attachment"];
    decide(attached || !response.canShowMIMEType ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}

- (WKWebView *)webView:(WKWebView *)web createWebViewWithConfiguration:(WKWebViewConfiguration *)config forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    (void)web;
    NSURL *url = action.request.URL;
    if (place(url, false, true, features.width != nil) == BROWSER) {
        if (is_web(url)) [NSWorkspace.sharedWorkspace openURL:url];
        return nil;
    }
    Page *page = [[Page alloc] initWithConfig:config];
    [self addTab:page];
    return page.web;
}

- (void)webViewDidClose:(WKWebView *)web { (void)web; [_window close]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)web { [web reload]; }

- (void)webView:(WKWebView *)web didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
    (void)web, (void)nav;
    // Cancelled loads and loads that became downloads are not failures.
    if (![error.domain isEqual:NSURLErrorDomain] || error.code == NSURLErrorCancelled) return;
    NSURL *url = error.userInfo[NSURLErrorFailingURLErrorKey] ?: app.home;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Onshape can’t connect";
    alert.informativeText = error.localizedDescription;
    [alert addButtonWithTitle:@"Try Again"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) [self load:url];
    }];
}

// Dialogs the page asks for

- (NSAlert *)ask:(NSString *)message cancel:(bool)cancel {
    NSAlert *alert = [NSAlert new];
    alert.messageText = message;
    [alert addButtonWithTitle:@"OK"];
    if (cancel) [alert addButtonWithTitle:@"Cancel"];
    return alert;
}

- (void)webView:(WKWebView *)web runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))done {
    (void)web, (void)frame;
    [[self ask:message cancel:false] beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) { (void)r; done(); }];
}

- (void)webView:(WKWebView *)web runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))done {
    (void)web, (void)frame;
    [[self ask:message cancel:true] beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) { done(r == NSAlertFirstButtonReturn); }];
}

- (void)webView:(WKWebView *)web runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)value initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))done {
    (void)web, (void)frame;
    NSAlert *alert = [self ask:prompt cancel:true];
    NSTextField *field = [NSTextField textFieldWithString:value ?: @""];
    field.frame = NSMakeRect(0, 0, 260, 24);
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) { done(r == NSAlertFirstButtonReturn ? field.stringValue : nil); }];
}

- (void)webView:(WKWebView *)web runOpenPanelWithParameters:(WKOpenPanelParameters *)want initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))done {
    (void)web, (void)frame;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = want.allowsMultipleSelection;
    panel.canChooseDirectories = want.allowsDirectories;
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) { done(r == NSModalResponseOK ? panel.URLs : nil); }];
}

// Exports

- (void)webView:(WKWebView *)web navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download { (void)web, (void)action; download.delegate = self; }
- (void)webView:(WKWebView *)web navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download { (void)web, (void)response; download.delegate = self; }

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *))done {
    (void)response;
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *folder = [files URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    name = name.lastPathComponent;
    NSURL *to = [folder URLByAppendingPathComponent:name];
    for (int i = 2; [files fileExistsAtPath:to.path]; i++) {
        NSString *next = [NSString stringWithFormat:@"%@ %d", name.stringByDeletingPathExtension, i];
        if (name.pathExtension.length) next = [next stringByAppendingPathExtension:name.pathExtension];
        to = [folder URLByAppendingPathComponent:next];
    }
    [_saving setObject:to forKey:download];
    done(to);
}

- (void)downloadDidFinish:(WKDownload *)download {
    // Bounces the Downloads stack in the Dock.
    NSURL *to = [_saving objectForKey:download];
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.apple.DownloadFileFinished" object:to.path];
    [_saving removeObjectForKey:download];
    [self closeIfOnlyADownload];
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)data {
    (void)data;
    [_saving removeObjectForKey:download];
    NSAlert *alert = [NSAlert alertWithError:error];
    [alert beginSheetModalForWindow:_window completionHandler:nil];
}

// A tab opened just to start a download has nothing to show.
- (void)closeIfOnlyADownload {
    if (!_web.backForwardList.currentItem && app.pages.count > 1) [_window close];
}

@end

@implementation App

- (Page *)open:(NSURL *)url {
    Page *page = [[Page alloc] initWithConfig:_config];
    [page load:url];
    return page;
}

- (Page *)front {
    id delegate = NSApp.keyWindow.delegate ?: NSApp.mainWindow.delegate;
    return [delegate isKindOfClass:Page.class] ? delegate : _pages.lastObject;
}

- (void)show:(NSURL *)url {
    Page *front = self.front, *page = [self open:url];
    front ? [front addTab:page] : [page.window makeKeyAndOrderFront:nil];
}

- (void)newWindowForTab:(id)sender { (void)sender; [self show:_home]; }

- (void)openNewWindow:(id)sender {
    (void)sender;
    Page *page = [self open:_home];
    page.window.tabbingMode = NSWindowTabbingModeDisallowed;
    [page.window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(page.window.frame) + 24, NSMaxY(page.window.frame) - 24)];
    [page.window makeKeyAndOrderFront:nil];
    page.window.tabbingMode = NSWindowTabbingModePreferred;
}

- (NSURL *)copiedLink {
    NSString *copied = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    NSURL *url = [NSURL URLWithString:[copied stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @""];
    return is_cad(url) ? url : nil;
}

- (void)openCopiedLink:(id)sender { (void)sender; if (self.copiedLink) [self show:self.copiedLink]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action != @selector(openCopiedLink:) || self.copiedLink; }

- (void)application:(NSApplication *)a openURLs:(NSArray<NSURL *> *)urls {
    (void)a;
    for (NSURL *url in urls) if (is_cad(url)) [self show:url];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    [self trimCache];
    if (_pages.count) return; // Opened with a link.
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    Page *first = nil;
    for (NSDictionary *tab in [saved arrayForKey:@"Tabs"]) {
        NSURL *url = [NSURL URLWithString:tab[@"url"]];
        if (!is_cad(url)) continue;
        Page *page = [[Page alloc] initWithConfig:_config];
        page.waiting = url;
        page.window.title = tab[@"title"];
        first ? [_pages[_pages.count - 2].window addTabbedWindow:page.window ordered:NSWindowAbove] : (void)(first = page);
    }
    if (!first) first = [self open:_home];
    NSUInteger at = (NSUInteger)[saved integerForKey:@"Tab"];
    Page *front = at < _pages.count ? _pages[at] : first;
    [front.window makeKeyAndOrderFront:nil];
    if (front.waiting) [front windowDidBecomeKey:n];
    [NSApp activate];
}

- (void)applicationWillTerminate:(NSNotification *)n {
    (void)n;
    NSMutableArray *tabs = [NSMutableArray new];
    NSInteger at = 0;
    Page *front = self.front;
    NSMutableOrderedSet<NSWindow *> *windows = [NSMutableOrderedSet new];
    for (Page *p in _pages) [windows addObjectsFromArray:p.window.tabbedWindows ?: @[ p.window ]];
    for (NSWindow *w in windows) {
        Page *p = (Page *)w.delegate;
        NSURL *url = p.waiting ?: p.web.URL;
        if (!is_cad(url) || [url.path hasPrefix:@"/signin"]) continue;
        if (p == front) at = (NSInteger)tabs.count;
        [tabs addObject:@{ @"url" : url.absoluteString, @"title" : w.title }];
    }
    [NSUserDefaults.standardUserDefaults setObject:tabs forKey:@"Tabs"];
    [NSUserDefaults.standardUserDefaults setInteger:at forKey:@"Tab"];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { (void)a; return YES; }

// Keeps the page cache small. Sign-in is stored elsewhere and is never touched.
- (void)trimCache {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    caches = [caches URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"none"];
    uint64_t size = 0;
    for (NSURL *file in [NSFileManager.defaultManager enumeratorAtURL:caches includingPropertiesForKeys:@[ NSURLFileAllocatedSizeKey ] options:0 errorHandler:nil]) {
        NSNumber *n = nil;
        [file getResourceValue:&n forKey:NSURLFileAllocatedSizeKey error:nil];
        size += n.unsignedLongLongValue;
    }
    if (size <= _cacheLimit) return;
    [_config.websiteDataStore removeDataOfTypes:[NSSet setWithObject:WKWebsiteDataTypeDiskCache] modifiedSince:NSDate.distantPast completionHandler:^{}];
}

@end

static NSMenu *menu_bar(NSString *spec) {
    NSMenu *bar = [NSMenu new], *menu = nil;
    for (NSString *line in [spec componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSArray<NSString *> *part = [line componentsSeparatedByString:@"\t"];
        if (part.count == 1) {
            menu = [[NSMenu alloc] initWithTitle:line];
            [bar addItemWithTitle:line action:nil keyEquivalent:@""].submenu = menu;
            if ([line isEqual:@"Window"]) NSApp.windowsMenu = menu;
        } else if ([part[1] isEqual:@"-"]) {
            [menu addItem:NSMenuItem.separatorItem];
        } else {
            [menu addItemWithTitle:part[1] action:NSSelectorFromString(part[2]) keyEquivalent:part[3]];
        }
    }
    return bar;
}

static WKWebViewConfiguration *configuration(void) {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    // Without this Onshape sees an unknown browser instead of Safari.
    NSString *safari = [NSBundle bundleWithPath:@"/Applications/Safari.app"].infoDictionary[@"CFBundleShortVersionString"] ?: @"27.0";
    config.applicationNameForUserAgent = [NSString stringWithFormat:@"Version/%@ Safari/605.1.15", safari];
    config.preferences.elementFullscreenEnabled = YES;
    config.preferences.javaScriptCanOpenWindowsAutomatically = YES;
    // WebKit draws at 60 frames a second even on 120 Hz screens. The switch is not public, so it is
    // skipped if a macOS update removes it.
    SEL list = NSSelectorFromString(@"_features"), set = NSSelectorFromString(@"_setEnabled:forFeature:");
    if ([WKPreferences respondsToSelector:list] && [config.preferences respondsToSelector:set]) {
        NSArray *features = ((NSArray * (*)(id, SEL))[WKPreferences methodForSelector:list])(WKPreferences.class, list);
        for (id feature in features) {
            if (![feature respondsToSelector:@selector(key)] || ![[feature key] isEqual:@"PreferPageRenderingUpdatesNear60FPSEnabled"]) continue;
            ((void (*)(id, SEL, BOOL, id))[config.preferences methodForSelector:set])(config.preferences, set, NO, feature);
        }
    }
    return config;
}

void ons_run(const uint8_t *home, size_t home_len, const uint8_t *menus, size_t menus_len, uint64_t cache_limit) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        app = [App new];
        app.home = [NSURL URLWithString:text(home, home_len)];
        app.cacheLimit = cache_limit;
        app.pages = [NSMutableArray new];
        app.config = configuration();
        NSApp.delegate = app;
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        NSApp.mainMenu = menu_bar(text(menus, menus_len));
        [NSApp run];
    }
}
