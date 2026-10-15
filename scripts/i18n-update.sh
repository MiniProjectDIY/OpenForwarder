#!/bin/sh
# Re-extract translatable strings and merge them into the translations.
#
#   scripts/i18n-update.sh
#
# Then translate the new/fuzzy entries in luci-app-smsforward/po/*/smsforward.po
# Needs gettext (msguniq, msgmerge) and the luci checkout from build-deps.sh.
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
P=${SMSF_HOST:-$REPO/tests/.host/master}
[ -f "$P/luci/build/i18n-scan.pl" ] || sh "$REPO/tests/host/build-deps.sh" master

cd "$REPO"
perl "$P/luci/build/i18n-scan.pl" luci-app-smsforward > luci-app-smsforward/po/templates/smsforward.pot

for po in luci-app-smsforward/po/*/smsforward.po; do
	msgmerge -q -U -N --no-wrap --backup=none "$po" luci-app-smsforward/po/templates/smsforward.pot
	printf '%s: ' "$po"
	msgfmt --statistics -o /dev/null "$po"
done
