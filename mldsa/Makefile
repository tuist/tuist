# Built by elixir_make, which sets ERTS_INCLUDE_DIR and MIX_APP_PATH.
PRIV_DIR = $(MIX_APP_PATH)/priv
NIF = $(PRIV_DIR)/mldsa_nif.so

# The portable C backend only: no assembly, so one build serves every
# platform the server and Atlas are built on. Every mldsa-native symbol is
# static, so the NIF exports nothing of the library.
CFLAGS ?= -O2
CFLAGS += -fPIC -std=c99 -Wall -Wextra -Wno-unused-function -I"$(ERTS_INCLUDE_DIR)" -Ic_src -Ic_src/vendor/mldsa \
	-DMLD_CONFIG_PARAMETER_SET=65 \
	-DMLD_CONFIG_NAMESPACE_PREFIX=mldsa \
	-DMLD_CONFIG_NO_RANDOMIZED_API \
	-DMLD_CONFIG_INTERNAL_API_QUALIFIER=static \
	-DMLD_CONFIG_EXTERNAL_API_QUALIFIER=static

ifeq ($(shell uname),Darwin)
	LDFLAGS += -dynamiclib -undefined dynamic_lookup
else
	LDFLAGS += -shared
endif

SOURCES = c_src/mldsa_nif.c $(shell find c_src/vendor -name '*.[ch]' -o -name '*.inc')

all: $(NIF)

$(NIF): $(SOURCES) Makefile
	@mkdir -p $(PRIV_DIR)
	$(CC) $(CFLAGS) c_src/mldsa_nif.c -o $@ $(LDFLAGS)

clean:
	rm -f $(NIF)

.PHONY: all clean
