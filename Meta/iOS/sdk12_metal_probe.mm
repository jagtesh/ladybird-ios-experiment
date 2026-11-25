// SPDX-License-Identifier: BSD-2-Clause
#import <Foundation/Foundation.h>
#import "Meta/CMake/vcpkg/overlay-ports/angle/ios12/AppleGPUFamily.h"

@interface FeatureSetRecorder : NSObject
@property MTLFeatureSet supported;
@property unsigned calls;
@end

@implementation FeatureSetRecorder
- (BOOL)supportsFeatureSet:(MTLFeatureSet)feature
{
    self.calls++;
    return self.supported == feature;
}
@end

int main()
{
    @autoreleasepool {
        FeatureSetRecorder* recorder = [FeatureSetRecorder new];
        constexpr MTLFeatureSet features[] = {
            MTLFeatureSet_iOS_GPUFamily1_v1, MTLFeatureSet_iOS_GPUFamily2_v1,
            MTLFeatureSet_iOS_GPUFamily3_v1, MTLFeatureSet_iOS_GPUFamily4_v1,
            MTLFeatureSet_iOS_GPUFamily5_v1,
        };
        for (unsigned enabled = 1; enabled <= 5; ++enabled) {
            recorder.supported = features[enabled - 1];
            for (unsigned requested = 0; requested <= 7; ++requested) {
                if (supportsAppleGPUFamilyOnIOS12((id<MTLDevice>)recorder, requested) != (requested == enabled))
                    return 1;
            }
        }
        return recorder.calls == 25 ? 0 : 2;
    }
}
