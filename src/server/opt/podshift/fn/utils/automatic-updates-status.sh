#!/usr/bin/env bash
# @file: automatic-updates-status.sh
# @source-dir: src/server/opt/podshift/fn/utils
# @dest-dir: /opt/podshift/fn/utils
# @host-edit: no
# @group: utils
# @category: helper
# @description: Prints the automatic updates state: missing, timer-off, security, all or download.
# @license: AGPL-3.0-or-later
# @license-url: https://github.com/vellamo-dev/podshift/blob/main/LICENSE
# @author: Vellamo.fyi

# @description: Prints one automatic updates state word to standard output.
# @details:
#   missing: the dnf-automatic package is not installed. timer-off: the timer is not enabled.
#   security: the timer is on, apply_updates is yes and upgrade_type is security.
#   all: the timer is on, apply_updates is yes and upgrade_type is default or all.
#   download: the timer is on and apply_updates is no.
#   Keys come from /etc/dnf/automatic.conf, then the packaged default file. Tests may set
#   PODSHIFT_AUTOMATIC_CONF and PODSHIFT_AUTOMATIC_CONF_DEFAULT.
# @stdout: one state word, without a trailing newline other than the usual one.
# @exitcode: 0 always.
automatic-updates-status() {
    local conf default_conf apply_updates upgrade_type file got

    if ! rpm -q --whatprovides dnf-automatic >/dev/null 2>&1; then
        printf 'missing\n'
        return 0
    fi
    if ! systemctl is-enabled --quiet dnf5-automatic.timer 2>/dev/null; then
        printf 'timer-off\n'
        return 0
    fi

    conf="${PODSHIFT_AUTOMATIC_CONF:-/etc/dnf/automatic.conf}"
    default_conf="${PODSHIFT_AUTOMATIC_CONF_DEFAULT:-/usr/share/dnf5/dnf5-plugins/automatic.conf}"
    apply_updates=""
    upgrade_type=""
    # First the site conf, then the packaged default: read apply_updates and upgrade_type
    for file in "${conf}" "${default_conf}"; do
        if [[ -f "${file}" ]]; then
            if [[ -z "${apply_updates}" ]]; then
                got="$(awk -F= '
                    /^[[:space:]]*[#;]/ { next }
                    /^[[:space:]]*$/ { next }
                    /^[[:space:]]*\[/ {
                        s = $0
                        sub(/^[[:space:]]+/, "", s)
                        sub(/[[:space:]]+$/, "", s)
                        sect = s
                        next
                    }
                    sect == "[commands]" {
                        k = $1
                        sub(/^[[:space:]]+/, "", k)
                        sub(/[[:space:]]+$/, "", k)
                        v = substr($0, index($0, "=") + 1)
                        sub(/^[[:space:]]+/, "", v)
                        sub(/[[:space:]]+$/, "", v)
                        if (k == "apply_updates") { print v; exit }
                    }
                ' "${file}")"
                apply_updates="${got}"
            fi
            if [[ -z "${upgrade_type}" ]]; then
                got="$(awk -F= '
                    /^[[:space:]]*[#;]/ { next }
                    /^[[:space:]]*$/ { next }
                    /^[[:space:]]*\[/ {
                        s = $0
                        sub(/^[[:space:]]+/, "", s)
                        sub(/[[:space:]]+$/, "", s)
                        sect = s
                        next
                    }
                    sect == "[commands]" {
                        k = $1
                        sub(/^[[:space:]]+/, "", k)
                        sub(/[[:space:]]+$/, "", k)
                        v = substr($0, index($0, "=") + 1)
                        sub(/^[[:space:]]+/, "", v)
                        sub(/[[:space:]]+$/, "", v)
                        if (k == "upgrade_type") { print v; exit }
                    }
                ' "${file}")"
                upgrade_type="${got}"
            fi
        fi
        [[ -n "${apply_updates}" && -n "${upgrade_type}" ]] && break
    done
    apply_updates="$(printf '%s' "${apply_updates}" | tr 'A-Z' 'a-z')"
    upgrade_type="$(printf '%s' "${upgrade_type}" | tr 'A-Z' 'a-z')"
    # Packaged defaults when a key is absent: apply_updates = no, upgrade_type = default.
    [[ -n "${apply_updates}" ]] || apply_updates="no"
    [[ -n "${upgrade_type}" ]] || upgrade_type="default"

    if [[ "${apply_updates}" != "yes" ]]; then
        printf 'download\n'
        return 0
    fi
    if [[ "${upgrade_type}" == "security" ]]; then
        printf 'security\n'
        return 0
    fi
    printf 'all\n'
    return 0
}
