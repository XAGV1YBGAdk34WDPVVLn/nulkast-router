.PHONY: image-builder image-build backup audit debloat apply-wifi apply-ap verify

ROUTER_HOST ?= 192.168.8.1
OPENWRT_VERSION ?= 25.12.6
BUILDER_IMAGE := nulkast-router-builder:latest
SSH_PUBKEY ?= $(HOME)/.ssh/id_ed25519.pub

# Build Dockerized OpenWrt ImageBuilder container (zero host installs)
image-builder:
	docker build -f image/Dockerfile.builder -t $(BUILDER_IMAGE) .

# Build clean debloated OpenWrt sysupgrade.bin for GL.iNet Flint 2 (glinet_gl-mt6000)
image-build: image-builder
	@test -f "$(SSH_PUBKEY)" || (echo "Missing SSH_PUBKEY=$(SSH_PUBKEY)" >&2; exit 1)
	docker run --rm \
		-v $(CURDIR):/src \
		-v "$(SSH_PUBKEY):/tmp/ssh_pubkeys.pub:ro" \
		-e OPENWRT_VERSION="$(OPENWRT_VERSION)" \
		-e ROUTER_HOSTNAME="$(or $(ROUTER_HOSTNAME),nulkast-router)" \
		-e AP_IP="$(or $(AP_IP),10.100.0.2)" \
		-e AP_NETMASK="$(or $(AP_NETMASK),255.255.255.0)" \
		-e AP_GATEWAY="$(or $(AP_GATEWAY),10.100.0.1)" \
		-e AP_DNS="$(or $(AP_DNS),10.100.0.1)" \
		-e WIFI_SSID="$(WIFI_SSID)" \
		-e WIFI_PSK="$(WIFI_PSK)" \
		-e WIFI_ENCRYPTION="$(or $(WIFI_ENCRYPTION),sae-mixed)" \
		-e WIFI_COUNTRY="$(or $(WIFI_COUNTRY),US)" \
		-e WIFI_2G_HTMODE="$(or $(WIFI_2G_HTMODE),HE20)" \
		-e WIFI_2G_TXPOWER="$(or $(WIFI_2G_TXPOWER),20)" \
		-e WIFI_5G_HTMODE="$(or $(WIFI_5G_HTMODE),HE80)" \
		-e WIFI_5G_CHANNEL="$(or $(WIFI_5G_CHANNEL),149)" \
		-e WIFI_5G_TXPOWER="$(or $(WIFI_5G_TXPOWER),30)" \
		-e ROUTER_TIMEZONE="$(or $(ROUTER_TIMEZONE),UTC)" \
		$(BUILDER_IMAGE) \
		/src/image/build_image.sh

backup:
	@ROUTER_HOST=$(ROUTER_HOST) ./scripts/flint2.sh backup

audit:
	@ROUTER_HOST=$(ROUTER_HOST) ./scripts/flint2.sh audit

debloat:
	@ROUTER_HOST=$(ROUTER_HOST) ./scripts/flint2.sh debloat

apply-wifi:
	@ROUTER_HOST=$(ROUTER_HOST) ./scripts/flint2.sh apply-wifi

apply-ap:
	@ROUTER_HOST=$(ROUTER_HOST) ./scripts/flint2.sh apply-ap

verify:
	@ROUTER_HOST=$(ROUTER_HOST) ./scripts/flint2.sh verify
