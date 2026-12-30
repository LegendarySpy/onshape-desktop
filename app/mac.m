// The parts of the app that macOS only offers to Objective-C: windows, menus and the web view.
// Choices about where pages go are made in onshape.blood.
#import <AppKit/AppKit.h>
#import <Security/Security.h>
#import <WebKit/WebKit.h>

uint32_t ons_place(const uint8_t *url, size_t url_len, const uint8_t *page, size_t page_len, bool clicked, bool new_window, bool sized);
bool ons_is_cad(const uint8_t *url, size_t len);
bool ons_resumable(const uint8_t *url, size_t len);
bool ons_is_sign_in(const uint8_t *url, size_t len);
bool ons_is_stl(const uint8_t *url, size_t len);
uint64_t ons_file_name(const uint8_t *part, size_t part_len, uint8_t *out, size_t out_len);
bool ons_keeps(const uint8_t *domain, size_t len);
uint64_t ons_update(const uint8_t *answer, size_t answer_len, const uint8_t *current, size_t current_len, const uint8_t *name, size_t name_len, uint8_t *out, size_t out_len);
bool ons_has_sha256(const uint8_t *file, size_t file_len, const uint8_t *sha256, size_t sha256_len);

enum { HERE, WINDOW, BROWSER, NOWHERE };

// The height of Onshape's toolbar, which the window buttons sit in.
static const CGFloat BAR = 40;

static const char SHELL[] =
#include "shell.js"
    ;
static const char SIGN_IN[] =
#include "signin.js"
    ;

#define BYTES(s) (const uint8_t *)(s).UTF8String, strlen((s).UTF8String)

static NSString *address(NSURL *url) { return url.absoluteString ?: @""; }
static bool is_cad(NSURL *url) { return ons_is_cad(BYTES(address(url))); }

static uint32_t place(NSURL *url, NSURL *page, bool clicked, bool new_window, bool sized) {
    return ons_place(BYTES(address(url)), BYTES(address(page)), clicked, new_window, sized);
}

static NSString *text(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding]; }

static NSURL *slicer(void) { return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.bambulab.bambu-studio"]; }

// Parts on their way to the slicer. Emptied at launch, and five minutes after each send.
static NSURL *outbox(void) { return [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"Onshape Parts"] isDirectory:YES]; }

// The saved sign-in, in the user's Keychain.
static NSDictionary *keychain_item(void) {
    return @{ (id)kSecClass : (id)kSecClassInternetPassword, (id)kSecAttrServer : @"cad.onshape.com", (id)kSecAttrLabel : @"Onshape app" };
}

static NSArray<NSString *> *saved_sign_in(void) {
    NSMutableDictionary *ask = keychain_item().mutableCopy;
    ask[(id)kSecReturnAttributes] = ask[(id)kSecReturnData] = @YES;
    CFTypeRef found = NULL;
    if (SecItemCopyMatching((CFDictionaryRef)ask, &found) != errSecSuccess) return nil;
    NSDictionary *item = CFBridgingRelease(found);
    NSString *password = [[NSString alloc] initWithData:item[(id)kSecValueData] encoding:NSUTF8StringEncoding];
    return item[(id)kSecAttrAccount] && password ? @[ item[(id)kSecAttrAccount], password ] : nil;
}

static void save_sign_in(NSArray<NSString *> *pair) {
    SecItemDelete((CFDictionaryRef)keychain_item());
    if (!pair) return;
    NSMutableDictionary *item = keychain_item().mutableCopy;
    item[(id)kSecAttrAccount] = pair[0];
    item[(id)kSecValueData] = [pair[1] dataUsingEncoding:NSUTF8StringEncoding];
    SecItemAdd((CFDictionaryRef)item, NULL);
}

// A web view without the browser items in its right-click menu.
@interface Web : WKWebView
@property NSEvent *press;
@end

@implementation Web
- (void)mouseDown:(NSEvent *)e { _press = e; [super mouseDown:e]; }
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)e {
    [super willOpenMenu:menu withEvent:e];
    NSArray *drop = @[ @"Reload", @"GoBack", @"GoForward", @"OpenLinkInNewWindow", @"DownloadLinkedFile", @"OpenImageInNewWindow", @"OpenFrameInNewWindow" ];
    for (NSMenuItem *item in menu.itemArray.copy) {
        NSString *name = [item.identifier stringByReplacingOccurrencesOfString:@"WKMenuItemIdentifier" withString:@""];
        if (name && [drop containsObject:name]) [menu removeItem:item];
    }
}
@end

// One window filled by a web view.
@interface Page : NSObject <NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler>
@property NSWindow *window;
@property Web *web;
@property NSMapTable<WKDownload *, NSURL *> *saving;
@property NSArray<NSString *> *typed; // An email and password that have not proved right yet.
@property NSDate *tried;
@property WKDownload *sending; // The part being fetched for the slicer, and its name.
@property NSString *sendingName;
@end

@interface App : NSObject <NSApplicationDelegate>
@property NSURL *home;
@property NSString *repo;
@property NSArray<NSString *> *update; // A newer release's version, address and SHA-256.
@property NSDate *checked;
@property uint64_t cacheLimit;
@property NSMutableArray<Page *> *pages;
@property WKWebViewConfiguration *config;
- (void)remember:(Page *)page;
@end

static App *app;

@implementation Page

- (instancetype)initWithConfig:(WKWebViewConfiguration *)config size:(NSSize)size {
    self = [super init];
    bool main = size.width == 0;
    if (main) size = NSMakeSize(1440, 900);
    _saving = [NSMapTable strongToStrongObjectsMapTable];
    // Each window needs its own script messages; everything else is shared.
    config = config.copy;
    config.userContentController = [WKUserContentController new];
    [config.userContentController addScriptMessageHandler:self name:@"shell"];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@(SHELL) injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    // Kept apart from the page's own scripts, which cannot reach it.
    WKContentWorld *apart = [WKContentWorld worldWithName:@"signin"];
    [config.userContentController addScriptMessageHandler:self contentWorld:apart name:@"signin"];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:@(SIGN_IN) injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:apart]];
    _web = [[Web alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) configuration:config];
    _web.navigationDelegate = self;
    _web.UIDelegate = self;
    // Stops the whole page, toolbar included, from bouncing past its ends. The switch is not public,
    // so it is skipped if a macOS update removes it. shell.js asks for the same in CSS.
    SEL bounce = NSSelectorFromString(@"_setRubberBandingEnabled:");
    if ([_web respondsToSelector:bounce]) ((void (*)(id, SEL, NSUInteger))[_web methodForSelector:bounce])(_web, bounce, 0);
    _window = [[NSWindow alloc] initWithContentRect:_web.frame
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.releasedWhenClosed = NO;
    _window.restorable = NO;
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.title = @"Onshape"; // Shown in the Window menu and Mission Control.
    _window.contentView = _web;
    _window.delegate = self;
    [_window center];
    if (main) {
        _window.minSize = NSMakeSize(800, 500);
        [_window setFrameUsingName:@"Main"];
        if (app.pages.count) [_window setFrameTopLeftPoint:[_window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(_window.frame) + 24, NSMaxY(_window.frame) - 24)]];
        else _window.frameAutosaveName = @"Main";
    }
    [_web addObserver:self forKeyPath:@"title" options:0 context:NULL];
    [app.pages addObject:self];
    [self placeButtons];
    return self;
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    (void)path, (void)object, (void)change, (void)context;
    if (_web.title.length) _window.title = _web.title;
}

- (void)load:(NSURL *)url { [_web loadRequest:[NSURLRequest requestWithURL:url]]; }

// Centers the window buttons in Onshape's toolbar. macOS puts them back whenever the window resizes.
- (void)placeButtons {
    if (_window.styleMask & NSWindowStyleMaskFullScreen) return;
    NSButton *close = [_window standardWindowButton:NSWindowCloseButton];
    NSView *bar = close.superview.superview;
    bar.frame = NSMakeRect(0, NSHeight(_window.frame) - BAR, NSWidth(_window.frame), BAR);
    CGFloat x = 14;
    for (NSNumber *kind in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ]) {
        NSButton *button = [_window standardWindowButton:kind.unsignedIntegerValue];
        [button setFrameOrigin:NSMakePoint(x, (BAR - NSHeight(button.frame)) / 2)];
        x += 20;
    }
}

- (void)markFullScreen {
    bool full = _window.styleMask & NSWindowStyleMaskFullScreen;
    [_web evaluateJavaScript:[NSString stringWithFormat:@"document.documentElement.classList.toggle('ons-full', %s)", full ? "true" : "false"] completionHandler:nil];
}

- (void)windowDidResize:(NSNotification *)n { (void)n; [self placeButtons]; }
- (void)windowDidBecomeKey:(NSNotification *)n { (void)n; [self placeButtons]; [_window makeFirstResponder:_web]; }
- (void)windowDidEnterFullScreen:(NSNotification *)n { (void)n; [self markFullScreen]; }
- (void)windowDidExitFullScreen:(NSNotification *)n { (void)n; [self placeButtons]; [self markFullScreen]; }

- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [app remember:self];
    [_web removeObserver:self forKeyPath:@"title"];
    [_web.configuration.userContentController removeAllScriptMessageHandlers];
    [_web stopLoading];
    [app.pages removeObject:self];
}

- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)message {
    (void)c;
    if (![message.body isKindOfClass:NSString.class]) return;
    if ([message.name isEqual:@"signin"]) return [self signIn:message.body];
    if ([message.body isEqual:@"drag"] && _web.press && NSEvent.pressedMouseButtons & 1) [_window performWindowDragWithEvent:_web.press];
    if ([message.body isEqual:@"zoom"]) [_window performZoom:nil];
    if ([message.body hasPrefix:@"parts "]) [self chooseFrom:[message.body substringFromIndex:6]];
}

// To the slicer

- (void)sendToSlicer:(id)s { (void)s; [_web evaluateJavaScript:@"onsParts(), 0" completionHandler:nil]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action != @selector(sendToSlicer:) || (slicer() && ons_resumable(BYTES(address(_web.URL)))); }

- (void)chooseFrom:(NSString *)list {
    NSMutableArray<NSArray<NSString *> *> *parts = [NSMutableArray new];
    for (NSString *line in [list componentsSeparatedByString:@"\n"]) {
        NSArray *part = [line componentsSeparatedByString:@"\t"];
        if (part.count == 2) [parts addObject:part];
    }
    if (!parts.count) return (void)[[self ask:@"Open a Part Studio with a part in it first." cancel:false] beginSheetModalForWindow:_window completionHandler:nil];
    if (parts.count == 1) return [self sendPart:parts[0]];
    NSMenu *menu = [NSMenu new];
    for (NSArray *part in parts) {
        NSMenuItem *item = [menu addItemWithTitle:part[0] action:@selector(sendChosen:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = part;
        if (part == parts[0]) [menu addItem:NSMenuItem.separatorItem];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
}

- (void)sendChosen:(NSMenuItem *)item { [self sendPart:item.representedObject]; }

- (void)sendPart:(NSArray<NSString *> *)part {
    NSURL *url = [NSURL URLWithString:part[1]];
    if (!ons_is_stl(BYTES(address(url)))) return;
    uint8_t name[512];
    _sendingName = text(name, ons_file_name(BYTES(part[0]), name, sizeof name));
    if (!_sendingName.length) _sendingName = @"Part.stl";
    [_web startDownloadUsingRequest:[NSURLRequest requestWithURL:url] completionHandler:^(WKDownload *download) {
        self.sending = download;
        download.delegate = self;
    }];
}

- (void)openInSlicer:(NSURL *)file {
    [NSWorkspace.sharedWorkspace openURLs:@[ file ] withApplicationAtURL:slicer() configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
    });
}

- (void)signIn:(NSString *)message {
    if (!is_cad(_web.URL)) return;
    bool on_form = ons_is_sign_in(BYTES(address(_web.URL)));
    if ([message isEqual:@"sign-in"] && on_form) {
        // Once, so that a changed password is asked for instead of tried again and again.
        NSArray *saved = _tried && _tried.timeIntervalSinceNow > -120 ? nil : saved_sign_in();
        if (!saved) return;
        _tried = [NSDate now];
        [_web callAsyncJavaScript:@"await onsSignIn(name, password)" arguments:@{ @"name" : saved[0], @"password" : saved[1] } inFrame:nil inContentWorld:[WKContentWorld worldWithName:@"signin"] completionHandler:nil];
    } else if ([message hasPrefix:@"typed "] && on_form) {
        NSArray *pair = [NSJSONSerialization JSONObjectWithData:[[message substringFromIndex:6] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if ([pair isKindOfClass:NSArray.class] && pair.count == 2) _typed = pair;
    } else if ([message isEqual:@"signed-in"] && ons_resumable(BYTES(address(_web.URL)))) {
        NSArray *pair = _typed;
        _typed = nil;
        if (pair && ![pair isEqual:saved_sign_in()]) [self offerToSave:pair];
    } else if ([message isEqual:@"signed-out"]) {
        save_sign_in(nil);
    }
}

- (void)offerToSave:(NSArray<NSString *> *)pair {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Stay signed in?";
    alert.informativeText = @"Onshape signs you out every few hours. Save your password in Keychain to sign back in automatically.";
    [alert addButtonWithTitle:@"Stay Signed In"];
    [alert addButtonWithTitle:@"Not Now"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) { if (r == NSAlertFirstButtonReturn) save_sign_in(pair); }];
}

- (void)goHome:(id)s { (void)s; [self load:app.home]; }
- (void)reloadPage:(id)s { (void)s; _web.URL ? [_web reload] : [self load:app.home]; }

// Pages

- (void)webView:(WKWebView *)web decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSURL *url = action.request.URL;
    if (action.shouldPerformDownload) return decide(WKNavigationActionPolicyDownload);
    // New windows are placed by createWebView below, and frames are the page's own business.
    if (!action.targetFrame.isMainFrame) return decide(WKNavigationActionPolicyAllow);
    uint32_t to = place(url, web.URL, action.navigationType == WKNavigationTypeLinkActivated, false, false);
    if (to == BROWSER) [NSWorkspace.sharedWorkspace openURL:url];
    decide(to == HERE ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)web decidePolicyForNavigationResponse:(WKNavigationResponse *)response decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    (void)web;
    NSString *how = nil;
    if ([response.response isKindOfClass:NSHTTPURLResponse.class]) how = [(NSHTTPURLResponse *)response.response valueForHTTPHeaderField:@"Content-Disposition"];
    bool attached = [how.lowercaseString hasPrefix:@"attachment"];
    decide(attached || !response.canShowMIMEType ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}

- (WKWebView *)webView:(WKWebView *)web createWebViewWithConfiguration:(WKWebViewConfiguration *)config forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    NSURL *url = action.request.URL;
    uint32_t to = place(url, web.URL, false, true, features.width != nil);
    if (to == BROWSER) [NSWorkspace.sharedWorkspace openURL:url];
    if (to != WINDOW) return nil;
    NSSize size = features.width ? NSMakeSize(MAX(features.width.doubleValue, 400), MAX(features.height.doubleValue, 400)) : NSZeroSize;
    Page *page = [[Page alloc] initWithConfig:config size:size];
    [page.window makeKeyAndOrderFront:nil];
    return page.web;
}

- (void)webView:(WKWebView *)web didCommitNavigation:(WKNavigation *)nav { (void)web, (void)nav; [self markFullScreen]; }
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
    NSFileManager *files = NSFileManager.defaultManager;
    if (download == _sending) {
        // An error page is not a part.
        bool good = ![response isKindOfClass:NSHTTPURLResponse.class] || ((NSHTTPURLResponse *)response).statusCode == 200;
        if (!good) {
            _sending = nil;
            [[self ask:@"Onshape couldn’t export this part." cancel:false] beginSheetModalForWindow:_window completionHandler:nil];
            return done(nil);
        }
        NSURL *own = [outbox() URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        [files createDirectoryAtURL:own withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *part = [own URLByAppendingPathComponent:_sendingName];
        [_saving setObject:part forKey:download];
        return done(part);
    }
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
    NSURL *to = [_saving objectForKey:download];
    if (download == _sending) {
        _sending = nil;
        [_saving removeObjectForKey:download];
        return [self openInSlicer:to];
    }
    // Bounces the Downloads stack in the Dock.
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.apple.DownloadFileFinished" object:to.path];
    [_saving removeObjectForKey:download];
    [self closeIfOnlyADownload];
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)data {
    (void)data;
    [_saving removeObjectForKey:download];
    if (download == _sending) _sending = nil;
    if (error.code == NSURLErrorCancelled) return;
    NSAlert *alert = [NSAlert alertWithError:error];
    [alert beginSheetModalForWindow:_window completionHandler:nil];
}

// A window opened just to start a download has nothing to show.
- (void)closeIfOnlyADownload {
    if (!_web.backForwardList.currentItem && app.pages.count > 1) [_window close];
}

@end

@implementation App

- (void)open:(NSURL *)url {
    Page *page = [[Page alloc] initWithConfig:_config size:NSZeroSize];
    [page load:url];
    [page.window makeKeyAndOrderFront:nil];
}

- (void)goHome:(id)sender { (void)sender; [self open:_home]; }

- (NSURL *)copiedLink {
    NSString *copied = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    NSURL *url = [NSURL URLWithString:[copied stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @""];
    return is_cad(url) ? url : nil;
}

- (void)openCopiedLink:(id)sender { (void)sender; if (self.copiedLink) [self open:self.copiedLink]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action != @selector(openCopiedLink:) || self.copiedLink; }

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    [self trimCache];
    [NSFileManager.defaultManager removeItemAtURL:outbox() error:nil];
    NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:@"Last"] ?: @"";
    [self open:ons_resumable(BYTES(last)) ? [NSURL URLWithString:last] : _home];
    [NSApp activate];
}

// Updates

static NSString *version(void) { return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @""; }

- (void)check:(void (^)(bool reached))done {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", _repo]];
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        (void)error;
        bool reached = data && ((NSHTTPURLResponse *)response).statusCode == 200;
        uint8_t out[2048];
        size_t n = reached ? ons_update(data.bytes, data.length, BYTES(version()), BYTES(@"Onshape-mac.zip"), out, sizeof out) : 0;
        NSArray *found = n ? [text(out, n) componentsSeparatedByString:@"\n"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (reached) self.update = found;
            [NSApp.mainMenu.itemArray[0].submenu itemAtIndex:0].badge = self.update ? [[NSMenuItemBadge alloc] initWithString:@"Update"] : nil;
            done(reached);
        });
    }] resume];
}

// Once a day. A new version is brought up once, and stays in About after that.
- (void)applicationDidBecomeActive:(NSNotification *)n {
    (void)n;
    if (_checked && _checked.timeIntervalSinceNow > -86400) return;
    _checked = [NSDate now];
    [self check:^(bool reached) {
        NSUserDefaults *kept = NSUserDefaults.standardUserDefaults;
        if (!self.update || [self.update[0] isEqual:[kept stringForKey:@"Offered"]]) return;
        [kept setObject:self.update[0] forKey:@"Offered"];
        [self showVersion:reached];
    }];
}

- (void)about:(id)s { (void)s; [self check:^(bool reached) { [self showVersion:reached]; }]; }

- (void)show:(NSAlert *)alert then:(void (^)(void))first {
    void (^done)(NSModalResponse) = ^(NSModalResponse r) { if (r == NSAlertFirstButtonReturn) first(); };
    NSWindow *window = NSApp.mainWindow ?: _pages.lastObject.window;
    if (window) [alert beginSheetModalForWindow:window completionHandler:done];
    else done([alert runModal]);
}

- (void)showVersion:(bool)reached {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Onshape Desktop";
    if (!_update) {
        alert.informativeText = [NSString stringWithFormat:@"Version %@\n%@", version(), reached ? @"Up to date" : @"Couldn’t check for updates"];
        return [self show:alert then:^{}];
    }
    alert.informativeText = [NSString stringWithFormat:@"Version %@ is available. You have %@.", _update[0], version()];
    [alert addButtonWithTitle:@"Update"];
    [alert addButtonWithTitle:@"Later"];
    [self show:alert then:^{ [self install]; }];
}

- (void)install {
    NSArray<NSString *> *update = _update;
    [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:update[1]] completionHandler:^(NSData *zip, NSURLResponse *response, NSError *error) {
        (void)response, (void)error;
        bool done = zip && ons_has_sha256(zip.bytes, zip.length, BYTES(update[2])) && replace_self(zip);
        dispatch_async(dispatch_get_main_queue(), ^{ done ? [self relaunch] : [self offerDownload]; });
    }] resume];
}

// Swaps this app for the one in the zip, if that is signed by the same developer. An app that was
// built without a developer's signature never matches, and is updated by hand.
static bool replace_self(NSData *zip) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *here = NSBundle.mainBundle.bundleURL;
    NSURL *folder = [files URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask appropriateForURL:here create:YES error:nil];
    if (!folder) return false;
    NSURL *packed = [folder URLByAppendingPathComponent:@"Onshape.zip"], *fresh = [folder URLByAppendingPathComponent:@"Onshape.app"];
    SecCodeRef me = NULL;
    SecStaticCodeRef mine = NULL, theirs = NULL;
    SecRequirementRef same = NULL;
    bool done = [zip writeToURL:packed atomically:NO];
    if (done) {
        NSTask *unzip = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/ditto"] arguments:@[ @"-x", @"-k", packed.path, folder.path ] error:nil terminationHandler:nil];
        [unzip waitUntilExit];
        done = unzip && unzip.terminationStatus == 0;
    }
    done = done && SecCodeCopySelf(kSecCSDefaultFlags, &me) == errSecSuccess && SecCodeCopyStaticCode(me, kSecCSDefaultFlags, &mine) == errSecSuccess &&
           SecCodeCopyDesignatedRequirement(mine, kSecCSDefaultFlags, &same) == errSecSuccess &&
           SecStaticCodeCreateWithPath((__bridge CFURLRef)fresh, kSecCSDefaultFlags, &theirs) == errSecSuccess &&
           SecStaticCodeCheckValidity(theirs, kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode, same) == errSecSuccess &&
           [files replaceItemAtURL:here withItemAtURL:fresh backupItemName:nil options:NSFileManagerItemReplacementUsingNewMetadataOnly resultingItemURL:nil error:nil];
    if (me) CFRelease(me);
    if (mine) CFRelease(mine);
    if (theirs) CFRelease(theirs);
    if (same) CFRelease(same);
    [files removeItemAtURL:folder error:nil];
    return done;
}

- (void)relaunch {
    NSString *wait = @"while kill -0 $0 2>/dev/null; do sleep 0.1; done; open \"$1\"";
    [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/sh"] arguments:@[ @"-c", wait, @(getpid()).stringValue, NSBundle.mainBundle.bundlePath ] error:nil terminationHandler:nil];
    // Quitting waits for blocks on the main queue, so it cannot start from one.
    [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:0];
}

- (void)offerDownload {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Onshape couldn’t update itself";
    alert.informativeText = @"You can download the new version instead.";
    [alert addButtonWithTitle:@"Open Download Page"];
    [alert addButtonWithTitle:@"Cancel"];
    [self show:alert then:^{ [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/latest", self.repo]]]; }];
}

// The next launch opens where this one ended.
- (void)remember:(Page *)page {
    if (ons_resumable(BYTES(address(page.web.URL)))) [NSUserDefaults.standardUserDefaults setObject:address(page.web.URL) forKey:@"Last"];
}

// WebKit forgets a sign-in that has no end date when the app closes. This gives Onshape's one, so
// it lasts until Onshape itself ends it or the user signs out.
- (void)keepSignIn:(void (^)(void))done {
    WKHTTPCookieStore *store = _config.websiteDataStore.httpCookieStore;
    [store getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
        dispatch_group_t all = dispatch_group_create();
        for (NSHTTPCookie *cookie in cookies) {
            if (!cookie.sessionOnly || !ons_keeps(BYTES(cookie.domain))) continue;
            NSMutableDictionary *kept = cookie.properties.mutableCopy;
            [kept removeObjectForKey:NSHTTPCookieDiscard];
            [kept removeObjectForKey:NSHTTPCookieMaximumAge];
            kept[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSinceNow:180 * 86400];
            if (cookie.HTTPOnly) kept[@"HttpOnly"] = @"TRUE";
            NSHTTPCookie *made = [NSHTTPCookie cookieWithProperties:kept];
            if (!made) continue;
            dispatch_group_enter(all);
            [store setCookie:made completionHandler:^{ dispatch_group_leave(all); }];
        }
        dispatch_group_notify(all, dispatch_get_main_queue(), done);
    }];
}

- (void)applicationDidResignActive:(NSNotification *)n { (void)n; [self keepSignIn:^{}]; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
    if (_pages.count) [self remember:[a.mainWindow.delegate isKindOfClass:Page.class] ? (Page *)a.mainWindow.delegate : _pages.lastObject];
    __block bool replied = false;
    void (^reply)(void) = ^{
        if (!replied) [a replyToApplicationShouldTerminate:YES];
        replied = true;
    };
    [self keepSignIn:reply];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), reply);
    return NSTerminateLater;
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

void ons_run(const uint8_t *home, size_t home_len, const uint8_t *repo, size_t repo_len, const uint8_t *menus, size_t menus_len, uint64_t cache_limit) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSWindow.allowsAutomaticWindowTabbing = NO;
        app = [App new];
        app.home = [NSURL URLWithString:text(home, home_len)];
        app.repo = text(repo, repo_len);
        app.cacheLimit = cache_limit;
        app.pages = [NSMutableArray new];
        app.config = configuration();
        NSApp.delegate = app;
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        NSApp.mainMenu = menu_bar(text(menus, menus_len));
        [NSApp run];
    }
}
