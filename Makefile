# TaoPriceRadar —— 淘宝商品页比价/历史价记录 tweak
# Linux + Theos + iPhoneOS16.5 SDK 交叉编译
# 工具链配置参考已验证成功的 qsnnoad-build 工程

TARGET := iphone:clang:16.5:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = com.taobao.taobao4iphone

DEBUG = 0
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PriceRadarTweak
PriceRadarTweak_FILES = Tweak.xm

PriceRadarTweak_CFLAGS = -fobjc-arc \
                         -Wno-deprecated-declarations \
                         -Wno-unused-parameter \
                         -Wno-unused-variable \
                         -Wno-unused-function \
                         -Wno-nullability-completeness \
                         -Wno-objc-method-access \
                         -Wno-objc-root-class \
                         -DPR_TWEAK_BUILD=1

PriceRadarTweak_FRAMEWORKS = Foundation UIKit CoreFoundation

# v2 自包含：不用 substrate/MSHookMessageEx（巨魔注入环境没有该运行时）
# 直接用 objc runtime method_setImplementation，因此不链接任何 tweak 库
# PriceRadarTweak_LIBRARIES = substrate  <-- 故意去掉

# 关键：强制 lld，否则系统 ld.bfd 报 "unrecognised emulation mode: llvm"
PriceRadarTweak_LDFLAGS = -fuse-ld=lld -mlinker-version=951 -undefined dynamic_lookup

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
