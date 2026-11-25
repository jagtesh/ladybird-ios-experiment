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
}

- (instancetype)initWithWebView:(Ladybird::IOS::WebView*)webView
{
    if ((self = [super initWithFrame:CGRectZero])) {
        _webView = webView;
        _frameStatsEnabled = [NSProcessInfo.processInfo.environment[@"LADYBIRD_IOS_FRAME_STATS"] isEqualToString:@"1"];
        self.backgroundColor = UIColor.whiteColor;
        self.opaque = YES;
        self.layer.contentsGravity = kCAGravityResize;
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
        _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayTick:)];
        _displayLink.paused = YES;
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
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

@interface LadybirdBrowserViewController () <UITextFieldDelegate>
@end

@implementation LadybirdBrowserViewController {
    AK::OwnPtr<Ladybird::IOS::WebView> _webView;
    LadybirdContentView* _contentView;
    UITextField* _locationField;
    UIButton* _backButton;
    UIButton* _forwardButton;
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
    toolbar.axis = UILayoutConstraintAxisHorizontal;
    toolbar.distribution = UIStackViewDistributionFill;
    toolbar.spacing = 8;
    toolbar.layoutMargins = UIEdgeInsetsMake(8, 8, 8, 8);
    toolbar.layoutMarginsRelativeArrangement = YES;
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;

    _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_backButton setTitle:@"‹" forState:UIControlStateNormal];
    [_backButton addTarget:self action:@selector(goBack) forControlEvents:UIControlEventTouchUpInside];
    [toolbar addArrangedSubview:_backButton];

    _forwardButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_forwardButton setTitle:@"›" forState:UIControlStateNormal];
    [_forwardButton addTarget:self action:@selector(goForward) forControlEvents:UIControlEventTouchUpInside];
    [toolbar addArrangedSubview:_forwardButton];

    auto* reload = [UIButton buttonWithType:UIButtonTypeSystem];
    [reload setTitle:@"↻" forState:UIControlStateNormal];
    [reload addTarget:self action:@selector(reload) forControlEvents:UIControlEventTouchUpInside];
    [toolbar addArrangedSubview:reload];

    _locationField = [[UITextField alloc] init];
    _locationField.borderStyle = UITextBorderStyleRoundedRect;
    _locationField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _locationField.autocorrectionType = UITextAutocorrectionTypeNo;
    _locationField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _locationField.keyboardType = UIKeyboardTypeURL;
    _locationField.returnKeyType = UIReturnKeyGo;
    _locationField.delegate = self;
    [toolbar addArrangedSubview:_locationField];

    // Without explicit priorities, UIStackView may give the flexible width to
    // one of the toolbar buttons and leave the address field at its tiny
    // intrinsic width on iOS 12.
    for (UIButton* button in @[ _backButton, _forwardButton, reload ]) {
        [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    [_locationField setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [_locationField setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    _contentView = [[LadybirdContentView alloc] initWithWebView:_webView.ptr()];
    _contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:toolbar];
    [self.view addSubview:_contentView];

    [NSLayoutConstraint activateConstraints:@[
        [toolbar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [toolbar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [toolbar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_contentView.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor],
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
                    return JSON.stringify({url: location.href, title: document.title});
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
- (void)reload { _webView->reload(); }

@end
