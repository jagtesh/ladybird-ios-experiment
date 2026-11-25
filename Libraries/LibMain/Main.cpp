/*
 * Copyright (c) 2021, Andreas Kling <andreas@ladybird.org>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/Format.h>
#include <AK/StringView.h>
#include <AK/Vector.h>
#include <LibCore/System.h>
#include <LibMain/Main.h>
#include <string.h>
#include <time.h>
#if defined(AK_OS_WINDOWS)
#    include <AK/Windows.h>
#elif defined(AK_OS_IOS)
#    include <dispatch/dispatch.h>
#    include <limits.h>
#    include <stdlib.h>
#    include <unistd.h>
#endif

namespace Main {

static int s_return_code_for_errors = 1;

int return_code_for_errors()
{
    return s_return_code_for_errors;
}

}

#ifdef AK_OS_IOS
static void exit_if_helper_was_reparented(void* context)
{
    auto expected_parent_pid = static_cast<pid_t>(reinterpret_cast<intptr_t>(context));
    if (getppid() != expected_parent_pid)
        _exit(0);
}

static void watch_helper_parent()
{
    auto* parent_value = getenv("LADYBIRD_HELPER_PARENT_PID");
    if (!parent_value)
        return;
    char* end = nullptr;
    auto parent = strtol(parent_value, &end, 10);
    if (end == parent_value || *end != '\0' || parent <= 1 || parent > INT_MAX)
        return;

    auto* context = reinterpret_cast<void*>(static_cast<intptr_t>(parent));
    exit_if_helper_was_reparented(context);

    // The Mach connection normally winds down its helper on the main loop.
    // Watch the Browser from a dispatch queue so a wedged main loop cannot
    // keep a helper alive after the Browser is force-quit or killed by iOS.
    auto source = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, static_cast<uintptr_t>(parent), DISPATCH_PROC_EXIT, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (!source)
        return;

    dispatch_set_context(source, context);
    dispatch_source_set_event_handler_f(source, [](void*) { _exit(0); });
    // The Browser may have exited between getppid() and source registration.
    dispatch_source_set_registration_handler_f(source, exit_if_helper_was_reparented);
    // Keep the source alive until this helper exits.
    dispatch_activate(source);
}
#endif

int main(int argc, char** argv)
{
#ifdef AK_OS_IOS
    watch_helper_parent();
#endif
    tzset();

#if defined(AK_OS_WINDOWS)
    windows_init();
#else
    // Raise the open file limit well above the platform default. Each decoded image is backed by its own shared-memory
    // file descriptor — so a document with thousands of images (or many open tabs) otherwise exhausts the descriptor
    // table, and aborts when the next descriptor is sent over IPC.
    if (auto result = Core::System::set_resource_limits(RLIMIT_NOFILE, 65536); result.is_error())
        warnln("Unable to increase open file limit: {}", result.error());
#endif

    Vector<StringView> arguments;
    arguments.ensure_capacity(argc);
    for (int i = 0; i < argc; ++i)
        arguments.unchecked_append({ argv[i], strlen(argv[i]) });

    auto result = ladybird_main({
        .argc = argc,
        .argv = argv,
        .strings = arguments.span(),
    });

#if defined(AK_OS_WINDOWS)
    windows_shutdown();
#endif

    if (result.is_error()) {
        auto error = result.release_error();
        warnln("\033[31;1mRuntime error\033[0m: {}", error);
        return Main::return_code_for_errors();
    }
    return result.value();
}
