/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/ByteString.h>
#include <LibURL/URL.h>
#include <stdio.h>
#include <stdlib.h>

namespace Web {

// Record fetch progress independently of script execution for the built-in fixture.
// Helpers inherit the app's temporary directory and the test launch environment.
template<typename... Args>
inline void trace_interaction_module(URL::URL const& url, CheckedFormatString<Args...> format, Args const&... args)
{
    if (url.scheme() != "resource"sv || url.serialize() != "resource://ladybird/about-pages/interaction.js"sv)
        return;
    auto* enabled = getenv("LADYBIRD_INTERACTION_TEST");
    auto* temporary_directory = getenv("TMPDIR");
    if (!enabled || StringView(enabled, strlen(enabled)) != "1"sv || !temporary_directory)
        return;
    auto path = ByteString::formatted("{}/ladybird-module-trace.log", temporary_directory);
    if (auto* file = fopen(path.characters(), "a")) {
        auto line = ByteString::formatted(move(format), args...);
        fprintf(file, "%s\n", line.characters());
        fclose(file);
    }
}

}
