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
    virtual bool should_use_os_geolocation() const override { return true; }

    bool m_is_pumping_events { false };
};

void keep_application_alive(NonnullOwnPtr<Application>);
Application& application();

}
