/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibCore/EventLoop.h>
#include <UI/iOS/IOSApplication.h>
#include <pthread.h>

namespace Ladybird::IOS {

static OwnPtr<Application> s_application;

Application::Application()
    : WebView::Application()
{
}

void Application::pump_events()
{
    // Core::EventLoop::current() is thread-local. The Application and its event
    // loop are created on UIKit's main thread before UIApplicationMain starts.
    VERIFY(pthread_main_np() != 0);
    if (m_is_pumping_events)
        return;
    m_is_pumping_events = true;
    Core::EventLoop::current().pump(Core::EventLoop::WaitMode::PollForEvents);
    m_is_pumping_events = false;
}

void keep_application_alive(NonnullOwnPtr<Application> application)
{
    VERIFY(!s_application);
    s_application = move(application);
}

Application& application()
{
    VERIFY(s_application);
    return *s_application;
}

}
