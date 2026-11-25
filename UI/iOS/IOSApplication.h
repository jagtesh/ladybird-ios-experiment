/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <LibWebView/Application.h>

namespace Ladybird::IOS {

class Application final : public WebView::Application {
    WEB_VIEW_APPLICATION(Application)

public:
    Application();

    void pump_events();

private:
    virtual bool should_coordinate_browser_process() const override { return false; }
    // The iOS UI only has one tab, and navigations keep its WebContent process.
    // An idle spare therefore consumes memory without speeding up navigation.
    virtual bool should_prewarm_web_content_process() const override { return false; }
    virtual bool should_use_os_geolocation() const override { return true; }
    // The Mach-backed iOS frontend cannot yet transfer a live page's backing
    // stores reliably during a same-tab WebContent process swap.
    virtual WebView::TabProcesses tab_processes() const override { return WebView::TabProcesses::PerTabWithoutSiteIsolation; }
    // UIPanGestureRecognizer reports the drag itself, but this bridge does not
    // synthesize momentum events after the user's finger lifts. Let the
    // compositor continue a flick using the velocity of the reported steps.
    virtual bool platform_reports_scroll_momentum() const override { return false; }

    bool m_is_pumping_events { false };
};

void keep_application_alive(NonnullOwnPtr<Application>);
Application& application();

}
