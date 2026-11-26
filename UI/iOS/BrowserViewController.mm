/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <UI/iOS/BrowserViewController.h>
#import <QuartzCore/QuartzCore.h>

#include <AK/OwnPtr.h>
#include <AK/String.h>
#include <AK/Utf16String.h>
#include <LibWebCommon/WebView/Debugger.h>
#include <LibWebView/Application.h>
#include <LibWebView/Settings.h>
#include <LibWebView/URL.h>
#include <UI/iOS/IOSWebView.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static BOOL interaction_test_enabled()
{
    static BOOL enabled = [NSProcessInfo.processInfo.environment[@"LADYBIRD_INTERACTION_TEST"] isEqualToString:@"1"];
    return enabled;
}

static char const* interaction_diagnostic_path()
{
    static NSString* path = interaction_test_enabled()
        ? [NSTemporaryDirectory() stringByAppendingPathComponent:@"ladybird-interaction.log"]
        : @"/tmp/ladybird-interaction.log";
    return path.fileSystemRepresentation;
}

static void interaction_diagnostic_log(char const* format, ...)
{
    auto* file = fopen(interaction_diagnostic_path(), "a");
    if (!file)
        return;
    va_list arguments;
    va_start(arguments, format);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wformat-nonliteral"
    vfprintf(file, format, arguments);
#pragma clang diagnostic pop
    va_end(arguments);
    fputc('\n', file);
    fclose(file);
}

@interface LadybirdContentView : UIView <UIKeyInput>
@property (nonatomic, copy) void (^requestInteractionSnapshot)(void);
- (instancetype)initWithWebView:(Ladybird::IOS::WebView*)webView;
- (void)frameAvailable;
- (void)stopDisplaying;
@end

@implementation LadybirdContentView {
    Ladybird::IOS::WebView* _webView;
    CGPoint _lastPanTranslation;
    CADisplayLink* _displayLink;
    BOOL _framePending;
    NSUInteger _acceptedFrameCount;
    NSUInteger _submittedFrameCount;
    NSUInteger _lastAcceptedCount;
    NSUInteger _lastSubmittedCount;
    CFTimeInterval _lastReportTime;
    BOOL _frameStatsEnabled;
    BOOL _useDirectSurface;
}

- (instancetype)initWithWebView:(Ladybird::IOS::WebView*)webView
{
    if ((self = [super initWithFrame:CGRectZero])) {
        _webView = webView;
        _frameStatsEnabled = [NSProcessInfo.processInfo.environment[@"LADYBIRD_IOS_FRAME_STATS"] isEqualToString:@"1"];
        _useDirectSurface = Ladybird::IOS::WebView::presents_iosurface_directly();
        if (_useDirectSurface)
            self.layer.actions = @{ @"contents": NSNull.null, @"contentsRect": NSNull.null };
        self.backgroundColor = UIColor.whiteColor;
        self.opaque = YES;
        self.layer.contentsGravity = kCAGravityResizeAspect;
        self.layer.contentsScale = UIScreen.mainScreen.scale;
        // The bridge currently exposes one stable touch pointer to LibWeb.
        self.multipleTouchEnabled = NO;
        auto* pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(didPan:)];
        [self addGestureRecognizer:pan];
        auto* tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(didTap:)];
        [tap requireGestureRecognizerToFail:pan];
        [self addGestureRecognizer:tap];

        // Present at the screen cadence. drawRect: would copy every Retina
        // frame into a second UIView backing store before Core Animation could
        // display it, which dominates scrolling time on older devices.
        if (!_useDirectSurface) {
            _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayTick:)];
            _displayLink.paused = YES;
            [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
    }
    return self;
}

- (void)stopDisplaying
{
    [_displayLink invalidate];
    _displayLink = nil;
    self.layer.contents = nil;
}

- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)hasText { return YES; }

- (void)insertText:(NSString*)text
{
    // UIKeyInput reports the software keyboard's Return button as inserted
    // text. Send it as a key event so single-line controls can perform their
    // Enter default action (including submitting a form).
    if ([text isEqualToString:@"\n"] || [text isEqualToString:@"\r"]) {
        interaction_diagnostic_log("ui return");
        _webView->send_return();
        return;
    }

    auto* utf8 = text.UTF8String;
    if (!utf8)
        return;
    _webView->insert_text(AK::Utf16String::from_utf8({ utf8, strlen(utf8) }));
}

- (void)deleteBackward
{
    _webView->delete_backward();
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    auto scale = UIScreen.mainScreen.scale;
    _webView->resize({ static_cast<int>(self.bounds.size.width * scale), static_cast<int>(self.bounds.size.height * scale) });
}

- (void)reportFrameStats
{
    if (!_frameStatsEnabled)
        return;
    auto now = CACurrentMediaTime();
    if (_lastReportTime && now - _lastReportTime < 1.0)
        return;
    if (_lastReportTime)
        interaction_diagnostic_log("frame stats t=%.3f interval=%.3f accepted=%lu submitted=%lu", now, now - _lastReportTime,
            static_cast<unsigned long>(_acceptedFrameCount - _lastAcceptedCount), static_cast<unsigned long>(_submittedFrameCount - _lastSubmittedCount));
    _lastReportTime = now;
    _lastAcceptedCount = _acceptedFrameCount;
    _lastSubmittedCount = _submittedFrameCount;
}

- (void)frameAvailable
{
    ++_acceptedFrameCount;
    [self reportFrameStats];
    // Keep the startup marker, but don't write to disk for every accepted
    // frame on the presentation thread outside the interaction test.
    if (_acceptedFrameCount == 1 || interaction_test_enabled())
        interaction_diagnostic_log("frame accepted count=%lu", static_cast<unsigned long>(_acceptedFrameCount));
    if (_useDirectSurface) {
        // The compositor already paces delivery to the display. Let Core
        // Animation consume the surface directly rather than decoding a
        // CGImage or waiting through a second display-link tick.
        if (auto surface = _webView->copy_current_surface()) {
            self.layer.contentsRect = _webView->current_frame_contents_rect(self.layer.contentsAreFlipped);
            self.layer.contents = (__bridge id)surface;
            CFRelease(surface);
            ++_submittedFrameCount;
        }
        return;
    }
    _framePending = YES;
    _displayLink.paused = NO;
}

- (void)displayTick:(CADisplayLink*)displayLink
{
    if (!_framePending) {
        displayLink.paused = YES;
        return;
    }
    _framePending = NO;

    auto image = _webView->copy_current_frame();
    if (!image) {
        displayLink.paused = YES;
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contentsRect = _webView->current_frame_contents_rect(self.layer.contentsAreFlipped);
    self.layer.contents = (__bridge id)image;
    [CATransaction commit];
    CGImageRelease(image);
    ++_submittedFrameCount;

    if (!_framePending)
        displayLink.paused = YES;
}

- (Web::DevicePixelPoint)devicePointForViewPoint:(CGPoint)point
{
    auto scale = UIScreen.mainScreen.scale;
    return { static_cast<int>(point.x * scale), static_cast<int>(point.y * scale) };
}

- (void)didTap:(UITapGestureRecognizer*)recognizer
{
    if (recognizer.state != UIGestureRecognizerStateEnded)
        return;

    // Wait for UIKit to distinguish a tap from a pan before sending either
    // half of the click. The old raw-touch path sent MouseDown first, then
    // frequently lost MouseUp when the pan recognizer noticed finger jitter.
    [self.window endEditing:YES];
    auto viewPoint = [recognizer locationInView:self];
    auto point = [self devicePointForViewPoint:viewPoint];
    interaction_diagnostic_log("ui tap view=%.1f,%.1f device=%d,%d", viewPoint.x, viewPoint.y, point.x().value(), point.y().value());
    _webView->send_touch(point, Web::MouseEvent::Type::MouseDown);
    _webView->send_touch(point, Web::MouseEvent::Type::MouseUp);
}

- (void)didPan:(UIPanGestureRecognizer*)recognizer
{
    auto state = recognizer.state;
    if (state == UIGestureRecognizerStateBegan)
        _lastPanTranslation = CGPointZero;
    else if (state != UIGestureRecognizerStateChanged && state != UIGestureRecognizerStateEnded && state != UIGestureRecognizerStateCancelled)
        return;

    auto translation = [recognizer translationInView:self];
    auto delta = CGPointMake(translation.x - _lastPanTranslation.x, translation.y - _lastPanTranslation.y);
    auto point = [self devicePointForViewPoint:[recognizer locationInView:self]];
    auto completed = state == UIGestureRecognizerStateEnded || state == UIGestureRecognizerStateCancelled;

    // Wheel deltas are CSS pixels (UIKit points before page zoom), while the
    // hit-test position is in device pixels. The compositor applies the DPR.
    // Flush the last drag delta before Ended, which the compositor may consume
    // to start a fling instead of scrolling. A zero Ended also allows snap.
    if (!completed || delta.x != 0 || delta.y != 0)
        _webView->send_scroll(point, -delta.x, -delta.y, Web::ScrollGesturePhase::Ongoing);
    if (completed)
        _webView->send_scroll(point, 0, 0, Web::ScrollGesturePhase::Ended);
    _lastPanTranslation = completed ? CGPointZero : translation;
}

@end

// Qt chrome uses 16-point paths and a 46-by-26 outlined menu tile. Draw them
// at the screen scale inside larger UIKit touch targets.
enum class ToolbarIcon { Back, Forward, Reload, Stop, Home, NightMode, LadybirdMenu };

static constexpr unsigned dark_chrome_surface = 0x303134;

static UIColor* chrome_color(unsigned rgb)
{
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}

static UIImage* home_toolbar_image()
{
    auto* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(28, 28)];
    auto* image = [renderer imageWithActions:^(UIGraphicsImageRendererContext*) {
        [UIColor.blackColor setStroke];
        auto* path = [UIBezierPath bezierPath];
        path.lineWidth = 2;
        path.lineCapStyle = kCGLineCapRound;
        path.lineJoinStyle = kCGLineJoinRound;
        [path moveToPoint:CGPointMake(4, 13)];
        [path addLineToPoint:CGPointMake(14, 4)];
        [path addLineToPoint:CGPointMake(24, 13)];
        [path moveToPoint:CGPointMake(7, 11)];
        [path addLineToPoint:CGPointMake(7, 23)];
        [path addLineToPoint:CGPointMake(12, 23)];
        [path addLineToPoint:CGPointMake(12, 17)];
        [path addLineToPoint:CGPointMake(16, 17)];
        [path addLineToPoint:CGPointMake(16, 23)];
        [path addLineToPoint:CGPointMake(21, 23)];
        [path addLineToPoint:CGPointMake(21, 11)];
        [path stroke];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage* toolbar_image(ToolbarIcon icon)
{
    if (icon == ToolbarIcon::Home)
        return home_toolbar_image();
    NSString* asset = nil;
    switch (icon) {
    case ToolbarIcon::Back: asset = @"ToolbarBack"; break;
    case ToolbarIcon::Forward: asset = @"ToolbarForward"; break;
    case ToolbarIcon::Reload: asset = @"ToolbarReload"; break;
    case ToolbarIcon::Stop: asset = @"ToolbarStop"; break;
    case ToolbarIcon::Home: break;
    case ToolbarIcon::NightMode: asset = @"ToolbarNightMode"; break;
    case ToolbarIcon::LadybirdMenu: break;
    }
    if (asset)
        return [[UIImage imageNamed:asset] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];

    CGFloat scale = 1.25;
    auto* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(46 * scale, 26 * scale)];
    auto* image = [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        CGContextScaleCTM(context.CGContext, scale, scale);
        auto* path = [UIBezierPath bezierPath];
        path.lineWidth = 1.5;
        path.lineCapStyle = kCGLineCapRound;
        path.lineJoinStyle = kCGLineJoinRound;
        [[UIColor colorWithWhite:0 alpha:0.14] setStroke];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0.5, 0.5, 45, 25) cornerRadius:6.5] stroke];
        [chrome_color(0x4b22ad) setStroke];
        // The same 2:3 Lissajous mark as UI/Qt/Icon.cpp.
        [path moveToPoint:CGPointMake(17, 13)];
        for (int i = 1; i <= 90; ++i) {
            double t = 2 * M_PI * i / 90;
            [path addLineToPoint:CGPointMake(17 + 9.09 * sin(2 * t), 13 + 7.36 * sin(3 * t))];
        }
        [path closePath];
        [path moveToPoint:CGPointMake(32.5, 12)];
        [path addLineToPoint:CGPointMake(35, 14.5)];
        [path addLineToPoint:CGPointMake(37.5, 12)];
        [path stroke];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@interface LadybirdBrowserViewController () <UITextFieldDelegate>
@end

@implementation LadybirdBrowserViewController {
    AK::OwnPtr<Ladybird::IOS::WebView> _webView;
    LadybirdContentView* _contentView;
    UITextField* _locationField;
    UIButton* _backButton;
    UIButton* _forwardButton;
    UIButton* _reloadButton;
    UIImage* _reloadImage;
    UIImage* _stopImage;
    UIView* _browserMenu;
    UIView* _browserMenuPanel;
    UIButton* _menuButton;
    UIButton* _nightButton;
    UIStackView* _toolbar;
    UIView* _divider;
    BOOL _nightMode;
}

- (UIButton*)toolbarButton:(ToolbarIcon)icon label:(NSString*)label action:(SEL)action
{
    auto* button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:toolbar_image(icon) forState:UIControlStateNormal];
    button.tintColor = chrome_color(0x3a3a40);
    button.accessibilityLabel = label;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.widthAnchor constraintEqualToConstant:icon == ToolbarIcon::LadybirdMenu ? 68 : 56].active = YES;
    [button.heightAnchor constraintEqualToConstant:56].active = YES;
    return button;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    unlink(interaction_diagnostic_path());
    interaction_diagnostic_log("view did load");
    self.view.backgroundColor = UIColor.whiteColor;

    auto scale = UIScreen.mainScreen.scale;
    _webView = Ladybird::IOS::WebView::create({ static_cast<int>(self.view.bounds.size.width * scale), static_cast<int>(self.view.bounds.size.height * scale) }, scale);

    auto* toolbar = [[UIStackView alloc] init];
    _toolbar = toolbar;
    toolbar.axis = UILayoutConstraintAxisHorizontal;
    toolbar.alignment = UIStackViewAlignmentCenter;
    toolbar.spacing = 0;
    toolbar.layoutMargins = UIEdgeInsetsMake(0, 8, 0, 8);
    toolbar.layoutMarginsRelativeArrangement = YES;
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;

    _backButton = [self toolbarButton:ToolbarIcon::Back label:@"Back" action:@selector(goBack)];
    _forwardButton = [self toolbarButton:ToolbarIcon::Forward label:@"Forward" action:@selector(goForward)];
    _reloadButton = [self toolbarButton:ToolbarIcon::Reload label:@"Reload" action:@selector(reloadOrStop)];
    _reloadImage = _reloadButton.currentImage;
    _stopImage = toolbar_image(ToolbarIcon::Stop);
    [toolbar addArrangedSubview:_backButton];
    [toolbar addArrangedSubview:_forwardButton];
    [toolbar addArrangedSubview:_reloadButton];
    auto* home = [self toolbarButton:ToolbarIcon::Home label:@"Home" action:@selector(openStartPage)];
    [toolbar addArrangedSubview:home];
    [toolbar setCustomSpacing:4 afterView:home];

    _locationField = [[UITextField alloc] init];
    _locationField.accessibilityLabel = @"Address";
    _locationField.placeholder = @"Enter URL";
    _locationField.font = [UIFont systemFontOfSize:15];
    _locationField.textColor = chrome_color(0x1d1d1f);
    _locationField.backgroundColor = [UIColor colorWithWhite:0.92 alpha:1];
    _locationField.layer.cornerRadius = 7;
    _locationField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 1)];
    _locationField.leftViewMode = UITextFieldViewModeAlways;
    [_locationField.heightAnchor constraintEqualToConstant:44].active = YES;
    _locationField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _locationField.autocorrectionType = UITextAutocorrectionTypeNo;
    _locationField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _locationField.keyboardType = UIKeyboardTypeURL;
    _locationField.returnKeyType = UIReturnKeyGo;
    _locationField.delegate = self;
    [toolbar addArrangedSubview:_locationField];

    _menuButton = [self toolbarButton:ToolbarIcon::LadybirdMenu label:@"Ladybird menu" action:@selector(showBrowserMenu:)];
    [toolbar setCustomSpacing:6 afterView:_locationField];
    [toolbar addArrangedSubview:_menuButton];
    _nightButton = [self toolbarButton:ToolbarIcon::NightMode label:@"Night mode" action:@selector(toggleNightMode)];
    [toolbar addArrangedSubview:_nightButton];

    [_locationField setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [_locationField setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    _contentView = [[LadybirdContentView alloc] initWithWebView:_webView.ptr()];
    _contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:toolbar];
    [self.view addSubview:_contentView];
    auto* divider = [[UIView alloc] init];
    _divider = divider;
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    divider.backgroundColor = chrome_color(0xd2d2d6);
    [self.view addSubview:divider];

    [NSLayoutConstraint activateConstraints:@[
        [toolbar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [toolbar.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [toolbar.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [divider.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [divider.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [divider.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor],
        [divider.heightAnchor constraintEqualToConstant:1.0 / scale],
        [_contentView.topAnchor constraintEqualToAnchor:divider.bottomAnchor],
        [_contentView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_contentView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_contentView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    __weak LadybirdBrowserViewController* weakSelf = self;
    BOOL testingInteraction = interaction_test_enabled();
    if (testingInteraction) {
        _contentView.isAccessibilityElement = YES;
        _contentView.accessibilityIdentifier = @"InteractionProbe";
        _contentView.requestInteractionSnapshot = ^{
            auto* controller = weakSelf;
            if (!controller)
                return;
            // Observe the rendered page. XCUITest sends every gesture through UIKit.
            controller->_webView->js_console_input(MUST(AK::String::from_utf8(R"JS((() => {
                if (location.protocol !== 'about:' || location.pathname !== 'interaction')
                    return JSON.stringify({url: location.href, title: document.title, width: innerWidth});
                const find = s => document.querySelector(s);
                const center = (e, offsetX=0, offsetY=0) => {
                    if (!e) return null;
                    const r = e.getBoundingClientRect();
                    return [r.x + r.width/2 + offsetX, r.y + r.height/2 + offsetY];
                };
                const iframe = find('iframe'), box = iframe.getBoundingClientRect();
                const button = iframe.contentDocument?.querySelector('button');
                return JSON.stringify({ initialized: document.documentElement.dataset.interactionInitialized === 'true',
                    checkbox: center(find('#css-toggle')), button: center(find('#js-button')), input: center(find('#test-input')),
                    iframe: center(button, box.x + iframe.clientLeft, box.y + iframe.clientTop),
                    inputFocused: document.activeElement === find('#test-input'),
                    checked: find('#css-toggle').checked, color: getComputedStyle(find('#css-state')).backgroundColor,
                    clicked: find('#js-state').classList.contains('active'),
                    iframeClicked: button?.textContent === 'iframe click worked',
                    submitted: find('#log').textContent.includes('submit: q=bird'), width: innerWidth });
            })())JS"sv)));
        };
        _webView->on_received_js_console_result = [weakSelf](WebView::DebuggerValue result) {
            auto* controller = weakSelf;
            if (!controller || result.type != WebView::DebuggerValueType::String)
                return;
            auto text = result.text.to_well_formed_utf8().to_byte_string();
            auto* content = controller->_contentView;
            CGRect frame = [content convertRect:content.bounds toView:content.window];
            // XCTest on iOS 12 reports the full window for UIKeyInput views.
            // Include the actual viewport alongside the DOM's CSS coordinates.
            NSData* data = [NSData dataWithBytes:text.characters() length:text.length()];
            NSMutableDictionary* snapshot = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
            if (![snapshot isKindOfClass:NSMutableDictionary.class])
                return;
            snapshot[@"viewport"] = @[ @(frame.origin.x), @(frame.origin.y), @(frame.size.width) ];
            NSData* payload = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
            content.accessibilityLabel = [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
        };
    }
    _webView->on_frame_available = [weakSelf, testingInteraction] {
        VERIFY(NSThread.isMainThread);
        auto* controller = weakSelf;
        if (controller) {
            [controller->_contentView frameAvailable];
            if (testingInteraction)
                controller->_contentView.requestInteractionSnapshot();
        }
    };
    _webView->on_url_change = [weakSelf](auto const& url) {
        VERIFY(NSThread.isMainThread);
        auto* controller = weakSelf;
        if (!controller)
            return;
        auto serialized = url.serialize().to_byte_string();
        interaction_diagnostic_log("url %s", serialized.characters());
        controller->_locationField.text = [NSString stringWithUTF8String:serialized.characters()];
        [controller updateNavigationButtons];
    };
    _webView->on_load_finish = [weakSelf, testingInteraction](auto const& url) {
        VERIFY(NSThread.isMainThread);
        auto* controller = weakSelf;
        if (!controller)
            return;
        auto serialized = url.serialize().to_byte_string();
        interaction_diagnostic_log("load finish %s", serialized.characters());
        // A navigation can finish without producing another changed frame.
        if (testingInteraction)
            controller->_contentView.requestInteractionSnapshot();
    };
    _webView->on_loading_state_change = [weakSelf](bool loading) {
        VERIFY(NSThread.isMainThread);
        interaction_diagnostic_log("loading %d", loading);
        auto* controller = weakSelf;
        if (controller)
            [controller updateNavigationButtons];
    };
    _webView->on_finish_handling_mouse_event = [testingInteraction](auto const& event, auto result) {
        if (!testingInteraction && event.type == Web::MouseEvent::Type::MouseWheel)
            return;
        interaction_diagnostic_log("input ack id=%llu type=%u result=%u",
            static_cast<unsigned long long>(event.id), static_cast<unsigned>(event.type), static_cast<unsigned>(result));
    };
    _webView->on_input_method_state_change = [weakSelf] {
        VERIFY(NSThread.isMainThread);
        auto* controller = weakSelf;
        if (!controller)
            return;
        if (controller->_webView->input_method_state().is_enabled)
            [controller->_contentView becomeFirstResponder];
        else
            [controller->_contentView resignFirstResponder];
    };

    // Performance probes can open a URL without polling DOM accessibility state on each frame.
    _locationField.text = NSProcessInfo.processInfo.environment[@"LADYBIRD_INTERACTION_START_URL"]
        ?: (testingInteraction ? @"about:interaction" : @"about:newtab");
    _nightMode = WebView::Application::settings().appearance().interface_theme == WebView::ThemePreference::Dark;
    [self updateToolbarAppearance];
    [self loadLocation];
}

- (void)dealloc
{
    [_contentView stopDisplaying];
    if (_webView) {
        _webView->on_frame_available = nullptr;
        _webView->on_url_change = nullptr;
        _webView->on_load_finish = nullptr;
        _webView->on_loading_state_change = nullptr;
        _webView->on_input_method_state_change = nullptr;
        _webView->on_finish_handling_mouse_event = nullptr;
    }
}

- (void)setApplicationActive:(BOOL)active
{
    if (_webView)
        _webView->set_active(active);
}

- (void)updateNavigationButtons
{
    _backButton.enabled = _webView->can_navigate_back();
    _forwardButton.enabled = _webView->can_navigate_forward();
    BOOL loading = _webView->is_loading();
    [_reloadButton setImage:loading ? _stopImage : _reloadImage forState:UIControlStateNormal];
    _reloadButton.accessibilityLabel = loading ? @"Stop loading" : @"Reload";
}

- (void)loadLocation
{
    auto* utf8 = _locationField.text.UTF8String;
    if (!utf8)
        return;
    auto input = MUST(AK::String::from_utf8({ utf8, strlen(utf8) }));
    if (auto url = WebView::sanitize_url(input); url.has_value()) {
        _webView->load_from_browser_ui(*url);
        [_locationField resignFirstResponder];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField*)textField
{
    (void)textField;
    [self loadLocation];
    return YES;
}

- (void)goBack { _webView->traverse_the_history_by_delta(-1); }
- (void)goForward { _webView->traverse_the_history_by_delta(1); }
- (void)reloadOrStop
{
    if (_webView->is_loading())
        _webView->stop_loading();
    else
        _webView->reload();
}

- (UIStatusBarStyle)preferredStatusBarStyle
{
    return _nightMode ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)updateToolbarAppearance
{
    self.view.backgroundColor = _nightMode ? chrome_color(0x202124) : UIColor.whiteColor;
    _contentView.backgroundColor = self.view.backgroundColor;
    UIColor* ink = _nightMode ? chrome_color(0xf1f3f4) : chrome_color(0x3a3a40);
    for (UIView* view in _toolbar.arrangedSubviews)
        view.tintColor = ink;
    _menuButton.backgroundColor = _nightMode ? chrome_color(dark_chrome_surface) : UIColor.clearColor;
    _menuButton.tintColor = _nightMode ? chrome_color(0xc6b1ff) : chrome_color(0x4b22ad);
    [self updateBrowserMenuAppearance];
    _menuButton.layer.cornerRadius = 8;
    _nightButton.accessibilityValue = _nightMode ? @"On" : @"Off";
    _nightButton.accessibilityTraits = UIAccessibilityTraitButton | (_nightMode ? UIAccessibilityTraitSelected : 0);
    _nightButton.tintColor = _nightMode ? chrome_color(0xfdd663) : ink;
    _divider.backgroundColor = _nightMode ? chrome_color(0x55565a) : chrome_color(0xd2d2d6);
    _locationField.textColor = ink;
    _locationField.keyboardAppearance = _nightMode ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    _locationField.backgroundColor = _nightMode ? chrome_color(dark_chrome_surface) : [UIColor colorWithWhite:0.92 alpha:1];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)toggleNightMode
{
    _nightMode = !_nightMode;
    auto& settings = WebView::Application::settings();
    auto appearance = settings.appearance();
    appearance.interface_theme = appearance.website_color_scheme = _nightMode ? WebView::ThemePreference::Dark : WebView::ThemePreference::Light;
    settings.set_appearance(appearance);
    auto content = settings.content_settings();
    content.enable_force_dark = _nightMode;
    settings.set_content_settings(move(content));
    [self updateToolbarAppearance];
}

- (void)textFieldDidBeginEditing:(UITextField*)field
{
    field.backgroundColor = _nightMode ? chrome_color(dark_chrome_surface) : UIColor.whiteColor;
    field.layer.borderColor = chrome_color(0x0a66d0).CGColor;
    field.layer.borderWidth = 2;
}

- (void)textFieldDidEndEditing:(UITextField*)field
{
    field.layer.borderWidth = 0;
    [self updateToolbarAppearance];
}

- (void)updateBrowserMenuAppearance
{
    _browserMenuPanel.backgroundColor = _nightMode ? chrome_color(dark_chrome_surface) : UIColor.whiteColor;
    _browserMenuPanel.tintColor = _nightMode ? chrome_color(0xf1f3f4) : chrome_color(0x1d1d1f);
    _browserMenuPanel.layer.borderColor = chrome_color(_nightMode ? 0x55565a : 0xbcbcc2).CGColor;
}

- (UIButton*)menuItem:(NSString*)title action:(SEL)action
{
    auto* item = [UIButton buttonWithType:UIButtonTypeSystem];
    [item setTitle:title forState:UIControlStateNormal];
    item.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    item.titleLabel.font = [UIFont systemFontOfSize:15];
    [item addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [item.heightAnchor constraintEqualToConstant:44].active = YES;
    return item;
}

- (void)showBrowserMenu:(UIButton*)sender
{
    [self.view endEditing:YES];
    if (_browserMenu)
        return;
    _browserMenu = [[UIView alloc] init];
    _browserMenu.translatesAutoresizingMaskIntoConstraints = NO;
    _browserMenu.accessibilityViewIsModal = YES;
    [self.view addSubview:_browserMenu];

    auto* dismiss = [UIButton buttonWithType:UIButtonTypeCustom];
    dismiss.translatesAutoresizingMaskIntoConstraints = NO;
    dismiss.accessibilityLabel = @"Dismiss menu";
    [dismiss addTarget:self action:@selector(closeBrowserMenu) forControlEvents:UIControlEventTouchUpInside];
    [_browserMenu addSubview:dismiss];

    auto* panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    _browserMenuPanel = panel;
    [self updateBrowserMenuAppearance];
    panel.layer.cornerRadius = 8;
    panel.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.16;
    panel.layer.shadowRadius = 6;
    panel.layer.shadowOffset = CGSizeMake(0, 3);
    [_browserMenu addSubview:panel];

    auto* start = [self menuItem:@"Open Start Page" action:@selector(openStartPage)];
    auto* items = [[UIStackView alloc] initWithArrangedSubviews:@[
        start, [self menuItem:@"Zoom In" action:@selector(zoomIn)],
        [self menuItem:@"Actual Size" action:@selector(resetZoom)], [self menuItem:@"Zoom Out" action:@selector(zoomOut)]
    ]];
    items.translatesAutoresizingMaskIntoConstraints = NO;
    items.axis = UILayoutConstraintAxisVertical;
    [panel addSubview:items];
    [NSLayoutConstraint activateConstraints:@[
        [_browserMenu.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_browserMenu.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_browserMenu.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_browserMenu.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [dismiss.topAnchor constraintEqualToAnchor:_browserMenu.topAnchor],
        [dismiss.bottomAnchor constraintEqualToAnchor:_browserMenu.bottomAnchor],
        [dismiss.leadingAnchor constraintEqualToAnchor:_browserMenu.leadingAnchor],
        [dismiss.trailingAnchor constraintEqualToAnchor:_browserMenu.trailingAnchor],
        [panel.trailingAnchor constraintEqualToAnchor:sender.trailingAnchor],
        [panel.topAnchor constraintEqualToAnchor:sender.bottomAnchor constant:2],
        [panel.widthAnchor constraintEqualToConstant:200],
        [items.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:12],
        [items.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-12],
        [items.topAnchor constraintEqualToAnchor:panel.topAnchor constant:4],
        [items.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-4],
    ]];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, start);
}

- (void)closeBrowserMenu
{
    [_browserMenu removeFromSuperview];
    _browserMenu = nil;
    _browserMenuPanel = nil;
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _menuButton);
}

- (BOOL)accessibilityPerformEscape
{
    if (!_browserMenu)
        return [super accessibilityPerformEscape];
    [self closeBrowserMenu];
    return YES;
}

- (void)openStartPage
{
    [self closeBrowserMenu];
    _locationField.text = @"about:newtab";
    [self loadLocation];
}

- (void)zoomIn
{
    [self closeBrowserMenu];
    _webView->zoom_in();
}

- (void)resetZoom
{
    [self closeBrowserMenu];
    _webView->reset_zoom();
}

- (void)zoomOut
{
    [self closeBrowserMenu];
    _webView->zoom_out();
}

@end
