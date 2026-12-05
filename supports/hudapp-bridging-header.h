//
//  hudapp-bridging-header.h
//  TrollSpeed
//
//  Created by Lessica on 2024/1/25.
//

#ifndef hudapp_bridging_header_h
#define hudapp_bridging_header_h

#import <Foundation/Foundation.h>

#import "HUDHelper.h"

typedef NSString * HUDUserDefaultsKey;

static HUDUserDefaultsKey const HUDUserDefaultsKeySelectedMode = @"selectedMode";
static HUDUserDefaultsKey const HUDUserDefaultsKeySelectedModeLandscape = @"selectedModeLandscape";
static HUDUserDefaultsKey const HUDUserDefaultsKeyCurrentPositionY = @"currentPositionY";
static HUDUserDefaultsKey const HUDUserDefaultsKeyCurrentLandscapePositionY = @"currentLandscapePositionY";
static HUDUserDefaultsKey const HUDUserDefaultsKeyCurrentPositionX = @"currentPositionX";
static HUDUserDefaultsKey const HUDUserDefaultsKeyCurrentLandscapePositionX = @"currentLandscapePositionX";
static HUDUserDefaultsKey const HUDUserDefaultsKeyPassthroughMode = @"passthroughMode";
static HUDUserDefaultsKey const HUDUserDefaultsKeySingleLineMode = @"singleLineMode";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesBitrate = @"usesBitrate";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesArrowPrefixes = @"usesArrowPrefixes";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesLargeFont = @"usesLargeFont";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesRotation = @"usesRotation";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesInvertedColor = @"usesInvertedColor";
static HUDUserDefaultsKey const HUDUserDefaultsKeyKeepInPlace = @"keepInPlace";
static HUDUserDefaultsKey const HUDUserDefaultsKeyHideAtSnapshot = @"hideAtSnapshot";
static HUDUserDefaultsKey const HUDUserDefaultsKeyDisplayMode = @"displayMode";

static HUDUserDefaultsKey const HUDUserDefaultsKeyCellularQuotaEnabled = @"cellularQuotaEnabled";
static HUDUserDefaultsKey const HUDUserDefaultsKeyCellularQuotaMB = @"cellularQuotaMB";
static HUDUserDefaultsKey const HUDUserDefaultsKeyDailyQuotaEnabled = @"dailyQuotaEnabled";
static HUDUserDefaultsKey const HUDUserDefaultsKeyDailyQuotaMB = @"dailyQuotaMB";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsageShowToday = @"usageShowToday";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsageShowTodayRemaining = @"usageShowTodayRemaining";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsageShowMonth = @"usageShowMonth";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsageShowMonthRemaining = @"usageShowMonthRemaining";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsagePositionX = @"usagePositionX";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsagePositionY = @"usagePositionY";

static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesCustomFontSize = @"usesCustomFontSize";
static HUDUserDefaultsKey const HUDUserDefaultsKeyRealCustomFontSize = @"realCustomFontSize";
static HUDUserDefaultsKey const HUDUserDefaultsKeyUsesCustomOffset = @"usesCustomOffset";
static HUDUserDefaultsKey const HUDUserDefaultsKeyRealCustomOffsetX = @"realCustomOffsetX";
static HUDUserDefaultsKey const HUDUserDefaultsKeyRealCustomOffsetY = @"realCustomOffsetY";

#endif /* hudapp_bridging_header_h */
