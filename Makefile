# PriceRadarTweak —— 京东(TrollStore)注入式领券/价格记录 tweak
# Linux + Theos + iPhoneOS16.5 SDK 交叉编译，见 .github/workflows/build.yml

export TARGET = iphone:clang:latest:14.0
export ARCHS  = arm64 arm64e
export DEBUG  = 0
export FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PriceRadarTweak

PriceRadarTweak_FILES = Tweak.xm

# ARC + 关掉 tweak 场景常见告警
PriceRadarTweak_CFLAGS = -fobjc-arc \
                         -Wno-deprecated-declarations \
                         -Wno-unused-function \
                         -Wno-nullability-completeness \
                         -Wno-objc-method-access \
                         -Wno-objc-root-class \
                         -DPR_TWEAK_BUILD=1

PriceRadarTweak_FRAMEWORKS = Foundation UIKit CoreFoundation

# substrate / ellekit 提供 CydiaSubstrate 运行时（TrollFools 注入场景需要）
PriceRadarTweak_LIBRARIES = substrate

# dylib 依赖运行时解析
PriceRadarTweak_LDFLAGS = -undefined dynamic_lookup

include $(THEOS_MAKE_PATH)/tweak.mk

# 编完把 dylib 复制到 packages/，方便直接拿去 TrollFools 注入
after-package::
	@mkdir -p "$(THEOS_PROJECT_DIR)/packages"
	@for f in "$(THEOS_OBJ_DIR)/$(TWEAK_NAME).dylib" "$(THEOS_OBJ_DIR)/debug/$(TWEAK_NAME).dylib"; do \
		if [ -f "$$f" ]; then \
			cp "$$f" "$(THEOS_PROJECT_DIR)/packages/$(TWEAK_NAME).dylib"; \
			echo "[dylib] $$f -> packages/$(TWEAK_NAME).dylib"; \
		fi; \
	done
