/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/RefPtr.h>
#include <AK/Utf16String.h>
#import <Foundation/Foundation.h>
#include <LibGfx/Bitmap.h>
#include <LibWebCommon/Page/InputEvent.h>
#include <LibWebView/PageBackingStores.h>
#include <UI/iOS/IOSWebView.h>

namespace Ladybird::IOS {

static void release_bitmap_provider(void* info, void const*, size_t)
{
    delete static_cast<RefPtr<Gfx::Bitmap>*>(info);
}

bool WebView::presents_iosurface_directly()
{
#ifdef GFX_SHARED_IMAGES_USE_IOSURFACE
    auto* value = NSProcessInfo.processInfo.environment[@"LADYBIRD_IOS_DIRECT_SURFACE"];
    return ![value isEqualToString:@"0"];
#else
    return false;
#endif
}

NonnullOwnPtr<WebView> WebView::create(Web::DevicePixelSize viewport_size, double device_pixel_ratio)
{
    auto view = adopt_own(*new WebView(viewport_size));
    view->initialize_tab(Web::HTML::VisibilityState::Visible);
    // All methods which access traversable() must run after initialize_tab().
    view->set_device_pixel_ratio_for_testing(view->page(), device_pixel_ratio);
    view->set_presents_from_cpu_memory(!presents_iosurface_directly());
    view->set_scales_frames_to_fit(true);
    view->set_window_size(viewport_size.to_type<int>());
    view->set_has_system_focus(true);
    return view;
}

WebView::WebView(Web::DevicePixelSize viewport_size)
    : ViewImplementation(::WebView::IsPrivate::No)
    , m_viewport_size(viewport_size)
{
}

void WebView::set_active(bool active)
{
    set_has_system_focus(active);
    set_system_visibility_state(active ? Web::HTML::VisibilityState::Visible : Web::HTML::VisibilityState::Hidden);
}

void WebView::resize(Web::DevicePixelSize viewport_size)
{
    if (m_viewport_size == viewport_size)
        return;
    m_viewport_size = viewport_size;
    set_window_size(viewport_size.to_type<int>());
    handle_resize();
}

void WebView::send_touch(Web::DevicePixelPoint point, Web::MouseEvent::Type type)
{
    bool pressed = type == Web::MouseEvent::Type::MouseDown;
    auto button = Web::UIEvents::MouseButton::Primary;
    Web::MouseEvent event {
        .type = type,
        .position = point,
        .screen_position = point,
        .button = button,
        .buttons = pressed ? button : Web::UIEvents::MouseButton::None,
        .modifiers = Web::UIEvents::KeyModifier::Mod_None,
        .click_count = 1,
    };
    // UIKit recognizes a single tap after ruling out a pan. Use one contact ID for
    // the pair so LibWeb dispatches touch events and its compatibility click once.
    event.pointer_data = Web::PointerInputData(Web::PointerProperties {
        .pointer_id = 1,
        .pointer_type = Web::PointerType::Touch,
        .pressure = pressed ? 0.5 : 0,
    });
    enqueue_input_event(move(event));
}

void WebView::send_scroll(Web::DevicePixelPoint point, double delta_x, double delta_y, Web::ScrollGesturePhase phase)
{
    enqueue_input_event(Web::MouseEvent {
        .type = Web::MouseEvent::Type::MouseWheel,
        .position = point,
        .screen_position = point,
        .button = Web::UIEvents::MouseButton::None,
        .buttons = Web::UIEvents::MouseButton::None,
        .modifiers = Web::UIEvents::KeyModifier::Mod_None,
        .wheel_delta_x = delta_x,
        .wheel_delta_y = delta_y,
        .wheel_tick_120ths_x = Web::wheel_tick_120ths_from_pixel_delta(delta_x, Web::WheelDeltaPrecision::Precise),
        .wheel_tick_120ths_y = Web::wheel_tick_120ths_from_pixel_delta(delta_y, Web::WheelDeltaPrecision::Precise),
        .wheel_delta_precision = Web::WheelDeltaPrecision::Precise,
        .scroll_gesture_phase = phase,
    });
}

void WebView::insert_text(Utf16String const& text)
{
    commit_text_from_input_method(text);
}

void WebView::send_return()
{
    for (auto type : { Web::KeyEvent::Type::KeyDown, Web::KeyEvent::Type::KeyUp }) {
        Web::KeyEvent event {
            .type = type,
            .key = Web::UIEvents::KeyCode::Key_Return,
            .code_point = '\n',
            .should_insert_text = type == Web::KeyEvent::Type::KeyDown,
        };
        enqueue_input_event(move(event));
    }
}

void WebView::delete_backward()
{
    Web::KeyEvent event {
        .type = Web::KeyEvent::Type::KeyDown,
        .key = Web::UIEvents::KeyCode::Key_Backspace,
    };
    enqueue_input_event(move(event));
}

void WebView::did_accept_presented_backing_store(i32, Gfx::IntRect)
{
    if (on_frame_available)
        on_frame_available();
}

CFTypeRef WebView::copy_current_surface() const
{
#ifdef GFX_SHARED_IMAGES_USE_IOSURFACE
    auto frame = backing_stores().displayed_frame();
    if (!frame.has_value() || !frame->shared_image_buffer)
        return nullptr;
    auto surface = static_cast<CFTypeRef>(frame->shared_image_buffer->iosurface_handle().core_foundation_pointer());
    return surface ? CFRetain(surface) : nullptr;
#else
    return nullptr;
#endif
}

CGRect WebView::current_frame_contents_rect(bool y_axis_points_down) const
{
    auto frame = backing_stores().displayed_frame();
    if (!frame.has_value() || !frame->shared_image_buffer)
        return CGRectZero;
    auto bitmap = frame->shared_image_buffer->bitmap_if_present();
    if (!bitmap || bitmap->size().is_empty() || frame->size.is_empty())
        return CGRectZero;
    auto width = static_cast<CGFloat>(min(frame->size.width(), bitmap->width())) / bitmap->width();
    auto height = static_cast<CGFloat>(min(frame->size.height(), bitmap->height())) / bitmap->height();
    // The backing store can be padded during resize. Exclude every pixel
    // outside the painted viewport, including in the previous frame.
    return CGRectMake(0, y_axis_points_down ? 0 : 1 - height, width, height);
}

CGImageRef WebView::copy_current_frame() const
{
    auto frame = backing_stores().displayed_frame();
    if (!frame.has_value() || !frame->shared_image_buffer)
        return nullptr;

    auto bitmap = frame->shared_image_buffer->bitmap_if_present();
    if (!bitmap)
        return nullptr;

    // Core Graphics may keep the provider alive after this method returns, so
    // retain the bitmap for exactly as long as it can access the pixel data.
    // Pointing the provider at the shareable bitmap avoids copying the whole
    // Retina framebuffer for every presented frame.
    auto* retained_bitmap = new RefPtr<Gfx::Bitmap>(bitmap);
    auto provider = CGDataProviderCreateWithData(retained_bitmap, bitmap->scanline_u8(0), bitmap->data_size(), release_bitmap_provider);
    if (!provider) {
        delete retained_bitmap;
        return nullptr;
    }
    auto color_space = CGColorSpaceCreateDeviceRGB();
    auto image = CGImageCreate(bitmap->width(), bitmap->height(), 8, 32, bitmap->pitch(), color_space,
        static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Little | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst)), provider, nullptr, false,
        kCGRenderingIntentDefault);
    CGColorSpaceRelease(color_space);
    CGDataProviderRelease(provider);
    return image;
}

}
