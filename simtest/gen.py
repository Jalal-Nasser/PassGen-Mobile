import os; os.makedirs('SimTest.xcodeproj', exist_ok=True)
open('SimTest.xcodeproj/project.pbxproj','w').write('''// !$*UTF8*$!
{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {
A1 = {isa = PBXProject; buildConfigurationList = A8; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = A2; productRefGroup = A3; projectDirPath = ""; projectRoot = ""; targets = (A4);};
A2 = {isa = PBXGroup; children = (A5, A3); sourceTree = "<group>";};
A3 = {isa = PBXGroup; children = (A6); name = Products; sourceTree = "<group>";};
A4 = {isa = PBXNativeTarget; buildConfigurationList = A9; buildPhases = (B1, B2); buildRules = (); dependencies = (); name = SimTest; productName = SimTest; productReference = A6; productType = "com.apple.product-type.bundle.ui-testing";};
A5 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SimTest.swift; sourceTree = "<group>";};
A6 = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = SimTest.xctest; sourceTree = BUILT_PRODUCTS_DIR;};
A7 = {isa = PBXBuildFile; fileRef = A5;};
B1 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A7); runOnlyForDeploymentPostprocessing = 0;};
B2 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;};
A8 = {isa = XCConfigurationList; buildConfigurations = (C1); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug;};
A9 = {isa = XCConfigurationList; buildConfigurations = (C2); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug;};
C1 = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.0; ONLY_ACTIVE_ARCH = YES; ENABLE_TESTABILITY = YES; SWIFT_OPTIMIZATION_LEVEL = "-Onone";}; name = Debug;};
C2 = {isa = XCBuildConfiguration; buildSettings = {PRODUCT_NAME = SimTest; PRODUCT_BUNDLE_IDENTIFIER = test.passgen.sim; GENERATE_INFOPLIST_FILE = YES; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = 1; CODE_SIGN_STYLE = Automatic; LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks @loader_path/Frameworks";}; name = Debug;};
}; rootObject = A1;}
''')
