/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <CoreGraphics/CoreGraphics.h>
#include <LibWebView/ViewImplementation.h>

namespace Ladybird::IOS {

class WebView final : public ::WebView::ViewImplementation {
public:
    AK_ALLOC_WITH_KMALLOC;

    static NonnullOwnPtr<WebView> create(Web::DevicePixelSize, double device_pixel_ratio);

    void set_active(bool);
    void resize(Web::DevicePixelSize);
    void send_touch(Web::DevicePixelPoint, Web::MouseEvent::Type);
    void send_scroll(Web::DevicePixelPoint, double delta_x, double delta_y, Web::ScrollGesturePhase);
    void insert_text(Utf16String const&);
    void send_return();
    void delete_backward();

    CGRect current_frame_contents_rect(bool y_axis_points_down) const;
    CGImageRef copy_current_frame() const CF_RETURNS_RETAINED;
    CFTypeRef copy_current_surface() const CF_RETURNS_RETAINED;
    static bool presents_iosurface_directly();

    Function<void()> on_frame_available;

private:
    explicit WebView(Web::DevicePixelSize);

    virtual Web::DevicePixelSize viewport_size() const override { return m_viewport_size; }
    virtual Gfx::IntPoint to_content_position(Gfx::IntPoint point) const override { return point; }
    virtual Gfx::IntPoint to_widget_position(Gfx::IntPoint point) const override { return point; }
    virtual void did_accept_presented_backing_store(i32, Gfx::IntRect) override;

    Web::DevicePixelSize m_viewport_size;
};

}
