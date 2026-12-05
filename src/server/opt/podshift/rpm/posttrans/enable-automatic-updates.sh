#!/usr/bin/env bash
# @file: enable-automatic-updates.sh
# @source-dir: src/server/opt/podshift/rpm/posttrans
# @dest-dir: /opt/podshift/rpm/posttrans
# @host-edit: no
# @group: posttrans
# @category: step
# @step: PS-PT-ASU
# @description: Enables automatic security updates on a server install.
# @license: AGPL-3.0-or-later
# @license-url: https://github.com/vellamo-dev/podshift/blob/main/LICENSE
# @author: Vellamo.fyi
#
# On a server install or upgrade, turns on dnf5-automatic.timer and, when
# /etc/dnf/automatic.conf does not exist, writes a minimal file that applies
# security updates only. An existing config is left as it is. A desktop
# install is skipped. The step never runs updates and never changes the
# timer schedule or reboot setting.

if [[ -z "${DIR_8F1FAD5AF333:-}" ]]; then
    DIR_8F1FAD5AF333="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
    readonly DIR_8F1FAD5AF333
fi

# @description: Enables automatic security updates on a server install.
# @exitcode: 0 always (non-fatal, failures are reported via [WARN]).
enable-automatic-updates() {
    # Reserved step tag (matches @step in the header).
    local -r step_tag="PS-PT-ASU"
    local state conf
    conf="/etc/dnf/automatic.conf"
    # shellcheck source=../../fn/utils/print-step-header.sh
    declare -F print-step-header >/dev/null || source "${DIR_8F1FAD5AF333}/../../fn/utils/print-step-header.sh"
    # shellcheck source=../../fn/utils/print-step-warn.sh
    declare -F print-step-warn >/dev/null || source "${DIR_8F1FAD5AF333}/../../fn/utils/print-step-warn.sh"
    # shellcheck source=../../fn/utils/print-step-skip.sh
    declare -F print-step-skip >/dev/null || source "${DIR_8F1FAD5AF333}/../../fn/utils/print-step-skip.sh"
    # shellcheck source=../../fn/utils/print-step-ok.sh
    declare -F print-step-ok >/dev/null || source "${DIR_8F1FAD5AF333}/../../fn/utils/print-step-ok.sh"
    print-step-header "${step_tag}" "Enabling automatic security updates..."

    # Desktop install: automatic updates stay as they are.
    # shellcheck source=../../fn/utils/is-install-type-desktop.sh
    declare -F is-install-type-desktop >/dev/null || source "${DIR_8F1FAD5AF333}/../../fn/utils/is-install-type-desktop.sh"
    if is-install-type-desktop; then
        print-step-skip "desktop install"
        return 0
    fi

    # shellcheck source=../../fn/utils/automatic-updates-status.sh
    declare -F automatic-updates-status >/dev/null || source "${DIR_8F1FAD5AF333}/../../fn/utils/automatic-updates-status.sh"
    state="$(automatic-updates-status)"
    case "${state}" in
        security|all)
            echo -e "\tAlready ${state}"
            print-step-ok
            return 0
            ;;
    esac

    if [[ ! -f "${conf}" ]]; then
        echo -e "\tWriting ${conf}"
        if mkdir -p "$(dirname "${conf}")" 2>/dev/null \
            && printf '%s\n' '[commands]' 'upgrade_type = security' 'apply_updates = yes' >"${conf}"; then
            chmod 0644 "${conf}" 2>/dev/null || true
        else
            print-step-warn "failed to write ${conf}."
        fi
    else
        echo -e "\tKeeping existing ${conf}"
    fi

    if systemctl is-enabled --quiet dnf5-automatic.timer 2>/dev/null; then
        echo -e "\tAlready enabled"
    else
        echo -e "\tEnabling dnf5-automatic.timer..."
        systemctl enable --now dnf5-automatic.timer 2>/dev/null \
            || print-step-warn "failed to enable dnf5-automatic.timer."
    fi

    print-step-ok
    return 0
}
