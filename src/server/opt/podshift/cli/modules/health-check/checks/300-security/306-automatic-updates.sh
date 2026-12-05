#!/usr/bin/env bash
# @file: 306-automatic-updates.sh
# @source-dir: src/server/opt/podshift/cli/modules/health-check/checks/300-security
# @dest-dir: /opt/podshift/cli/modules/health-check/checks/300-security
# @host-edit: no
# @group: health-check
# @category: check
# @title: Automatic updates
# @run-as: any
# @install-type: server
# @description: Verifies automatic security updates are on.
# @rationale: Without them, security fixes wait until someone updates the server by hand.
# @fix: sudo systemctl enable --now dnf5-automatic.timer. Timing and reboots: man dnf5-automatic and /etc/dnf/automatic.conf
# @license: AGPL-3.0-or-later
# @license-url: https://github.com/vellamo-dev/podshift/blob/main/LICENSE
# @author: Vellamo.fyi

if [[ -z "${DIR_1C4F0F35840B:-}" ]]; then
    DIR_1C4F0F35840B="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
    readonly DIR_1C4F0F35840B
fi

# @description: Runs the automatic-updates check.
# @stdout: one TSV line: automatic-updates<TAB><status><TAB><detail>.
# @exitcode: 0 = OK, 1 = WARN.

health-check-automatic-updates() {
    local state detail
    # shellcheck source=../../../../../fn/utils/automatic-updates-status.sh
    declare -F automatic-updates-status >/dev/null || source "${DIR_1C4F0F35840B}/../../../../../fn/utils/automatic-updates-status.sh"
    state="$(automatic-updates-status)"
    case "${state}" in
        security)
            printf 'automatic-updates\tOK\tsecurity updates\n'
            return 0
            ;;
        all)
            printf 'automatic-updates\tOK\tall updates\n'
            return 0
            ;;
        missing)
            detail="not installed"
            ;;
        timer-off)
            detail="timer not enabled"
            ;;
        download)
            detail="download only"
            ;;
        *)
            detail="${state:-unknown}"
            ;;
    esac
    printf 'automatic-updates\tWARN\t%s\n' "${detail}"
    return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    health-check-automatic-updates
fi
