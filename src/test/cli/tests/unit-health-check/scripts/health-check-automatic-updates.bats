#!/usr/bin/env bats
# Unit tests for automatic-updates-status and health-check-automatic-updates.
# Run with: ./test unit-health-check

setup() {
    local src
    src="${TST_PODSHIFT_DIR}/fn/utils/automatic-updates-status.sh"
    # shellcheck source=../../../../../server/opt/podshift/fn/utils/automatic-updates-status.sh
    source "${src}"
    source "${TST_PODSHIFT_DIR}/cli/modules/health-check/checks/300-security/306-automatic-updates.sh"
    ROOT="${BATS_TEST_TMPDIR}/root"
    BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${BIN}" "${ROOT}/etc/dnf" "${ROOT}/usr/share/dnf5/dnf5-plugins"
    export PODSHIFT_AUTOMATIC_CONF="${ROOT}/etc/dnf/automatic.conf"
    export PODSHIFT_AUTOMATIC_CONF_DEFAULT="${ROOT}/usr/share/dnf5/dnf5-plugins/automatic.conf"
    export STUB_AUTOMATIC_PKG=0 STUB_AUTOMATIC_TIMER=0
    printf '%s\n' '#!/bin/sh' \
        'if [ "${STUB_AUTOMATIC_PKG:-0}" = "1" ]; then exit 0; fi' \
        'echo "package dnf-automatic is not installed" >&2' \
        'exit 1' >"${BIN}/rpm"
    printf '%s\n' '#!/bin/sh' \
        'if [ "$1" = "is-enabled" ]; then' \
        '  [ "${STUB_AUTOMATIC_TIMER:-0}" = "1" ] && exit 0' \
        '  exit 1' \
        'fi' \
        'exit 1' >"${BIN}/systemctl"
    chmod 0755 "${BIN}/rpm" "${BIN}/systemctl"
    export PATH="${BIN}:${PATH}"
}

write_conf() {
    printf '%s\n' '[commands]' "upgrade_type = $1" "apply_updates = $2" >"$3"
}

@test "missing: package not installed is missing and a health-check warning" {
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "missing" ]
    run health-check-automatic-updates
    [ "${status}" -eq 1 ]
    [ "${output}" = $'automatic-updates\tWARN\tnot installed' ]
}

@test "timer-off: installed package with the timer disabled is a warning" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=0
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "timer-off" ]
    run health-check-automatic-updates
    [ "${status}" -eq 1 ]
    [ "${output}" = $'automatic-updates\tWARN\ttimer not enabled' ]
}

@test "security: timer on, apply_updates yes, upgrade_type security is OK" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=1
    write_conf security yes "${PODSHIFT_AUTOMATIC_CONF}"
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "security" ]
    run health-check-automatic-updates
    [ "${status}" -eq 0 ]
    [ "${output}" = $'automatic-updates\tOK\tsecurity updates' ]
}

@test "all: timer on, apply_updates yes, upgrade_type default is OK" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=1
    write_conf default yes "${PODSHIFT_AUTOMATIC_CONF}"
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "all" ]
    run health-check-automatic-updates
    [ "${status}" -eq 0 ]
    [ "${output}" = $'automatic-updates\tOK\tall updates' ]
}

@test "download: timer on, apply_updates no is a warning" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=1
    write_conf security no "${PODSHIFT_AUTOMATIC_CONF}"
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "download" ]
    run health-check-automatic-updates
    [ "${status}" -eq 1 ]
    [ "${output}" = $'automatic-updates\tWARN\tdownload only' ]
}

@test "all also matches upgrade_type all" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=1
    write_conf all yes "${PODSHIFT_AUTOMATIC_CONF}"
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "all" ]
}

@test "keys in /etc override the packaged default file" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=1
    write_conf default no "${PODSHIFT_AUTOMATIC_CONF_DEFAULT}"
    write_conf security yes "${PODSHIFT_AUTOMATIC_CONF}"
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "security" ]
}

@test "missing /etc file falls back to the packaged defaults" {
    export STUB_AUTOMATIC_PKG=1 STUB_AUTOMATIC_TIMER=1
    write_conf default no "${PODSHIFT_AUTOMATIC_CONF_DEFAULT}"
    run automatic-updates-status
    [ "${status}" -eq 0 ]
    [ "${output}" = "download" ]
}
