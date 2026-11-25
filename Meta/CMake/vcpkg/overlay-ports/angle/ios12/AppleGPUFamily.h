// SPDX-License-Identifier: BSD-2-Clause
#pragma once

#import <Metal/MTLDevice.h>

// iOS 12 has named feature sets for Apple GPU families 1 through 5.
// Query the first feature set of each family. Later revisions are stronger
// requirements and would incorrectly exclude some supported devices.
static inline bool supportsAppleGPUFamilyOnIOS12(id<MTLDevice> device, unsigned family)
{
    switch (family) {
    case 1:
        return [device supportsFeatureSet:MTLFeatureSet_iOS_GPUFamily1_v1];
    case 2:
        return [device supportsFeatureSet:MTLFeatureSet_iOS_GPUFamily2_v1];
    case 3:
        return [device supportsFeatureSet:MTLFeatureSet_iOS_GPUFamily3_v1];
    case 4:
        return [device supportsFeatureSet:MTLFeatureSet_iOS_GPUFamily4_v1];
    case 5:
        return [device supportsFeatureSet:MTLFeatureSet_iOS_GPUFamily5_v1];
    default:
        return false;
    }
}
