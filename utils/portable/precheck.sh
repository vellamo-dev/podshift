#!/usr/bin/env bash
# @file: precheck.sh
# @source-dir: utils/portable
# @group: portable
# @category: entry
# @description: Checks whether PodShift can be installed and run on this machine, without changing anything.
# @details:
#   Answers one question before you install PodShift: can PodShift be installed on this
#   machine, and will it work here? It gathers facts about the system, shows them, then
#   checks them step by step. A blocker stops the run.
#   Run it with one line (with sudo it also does a dnf dry run):
#   curl -fsSL https://raw.githubusercontent.com/vellamo-dev/podshift/stable/utils/portable/precheck.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/vellamo-dev/podshift/stable/utils/portable/precheck.sh | sudo bash
#   curl -fsSL https://raw.githubusercontent.com/vellamo-dev/podshift/stable/utils/portable/precheck.sh | bash -s -- --json
#   Read-only: it never installs anything, never enables a repository and never writes a
#   file. Only dnf itself may refresh its metadata cache when it is asked which package
#   versions are available.
#   Exit codes: 0 Ready, 1 Ready with warnings, 2 Not possible, 3 Installed, 4 wrong option.
#   This file is the single-file exception to the repository's one-function-per-file rule
#   (see docs/coding.md, Functions): it has to run on its own, so it holds several functions
#   and sources nothing. It needs Bash 3.2 or newer and tools that Fedora ships. Every
#   optional tool is checked with command -v. All code is inside functions and the last line
#   calls main, so a download that is cut off does nothing.
# @license: AGPL-3.0-or-later
# @license-url: https://github.com/vellamo-dev/podshift/blob/main/LICENSE
# @author: Vellamo.fyi

# Under sh (dash) or a very old Bash, say so and stop. POSIX syntax only here.
if [ -z "${BASH_VERSION:-}" ]; then
    echo "precheck: this script needs Bash. Run it with bash, for example: curl -fsSL <url> | bash" >&2
    exit 2
fi

# @description: Sets the constants, the default modes and the empty result lists.
# @details:
#   Keep the constants in sync with the PodShift sources named in the comments below.
#   PRECHECK_ROOT, when set by the tests, becomes PC_ROOT and stands in for / when files are read.
# @exitcode: 0 always.
pc_init() {
    PC_VERSION="0.2.4"
    # Same as PODSHIFT_MIN_FEDORA in src/server/opt/podshift/conf/main.conf.
    PC_MIN_FEDORA=45
    # Podman 6 is planned for Fedora 45 (docs/design-choices.md, Fedora Server).
    PC_MIN_PODMAN="6.0"
    # PodShift's own scripts: the test lab needs Bash 5.0 (TST_BASH_MIN_VERSION),
    # and the server code uses Bash 4 features (mapfile, ${var,,}).
    PC_MIN_BASH="5.0"
    # This script itself.
    PC_SELF_MIN_BASH="3.2"
    # Keep in sync with Requires in podshift.spec, in the same order (precheck-unit checks it).
    PC_REQUIRES="podman NetworkManager firewalld openssh-server shadow-utils policycoreutils-python-utils fail2ban dnf5-plugin-automatic jq unzip cockpit cockpit-podman cockpit-selinux cockpit-files pcp python3-pcp tree nano less glow"
    # docs/usage.md: sudo dnf copr enable -y vellamo/podshift
    PC_COPR="vellamo/podshift"
    PC_COPR_REPO_ID="copr:copr.fedorainfracloud.org:vellamo:podshift"
    PC_COPR_REPO_FILE="/etc/yum.repos.d/_copr:copr.fedorainfracloud.org:vellamo:podshift.repo"
    # PODSHIFT_DESKTOP_FLAG in src/server/opt/podshift/conf/main.conf.
    PC_DESKTOP_FLAG="/etc/podshift-desktop"
    # Ports PodShift opens (src/server/etc/firewalld/services/podshift.xml).
    PC_PORTS="80 81 443 1022"
    # PodShift's default connection: PODSHIFT_NW_INITIALIZER-PODSHIFT_NW_DEVICE
    # in src/server/opt/podshift/assets/tpl/runtime.conf.
    PC_NW_DEFAULT_INIT="cloud-init"
    PC_NW_DEFAULT_DEV="eth0"
    PC_NW_DEFAULT_CONN="${PC_NW_DEFAULT_INIT}-${PC_NW_DEFAULT_DEV}"
    # NetworkManager keyfiles, the folder nw-config-ips reads.
    PC_NW_CONN_DIR="/etc/NetworkManager/system-connections"
    # User and groups from PodShift's sysusers.d file.
    PC_USER_UID=300
    PC_DOCS="https://github.com/vellamo-dev/podshift/blob/main/docs"

    # Hidden test hook: a folder that stands in for / when reading files.
    PC_ROOT="${PRECHECK_ROOT:-}"
    PC_MODE="plain"
    PC_JSON="no"
    PC_TIMEOUT=""

    # Results, one entry per check line.
    PC_N=0
    PC_R_SECTION=()
    PC_R_STATUS=()
    PC_R_NAME=()
    PC_R_NOTE=()
    PC_R_DETAIL=()
    # Sections for the Summary.
    PC_S_N=0
    PC_S_TITLE=()
    PC_S_STATUS=()
    PC_S_PROBLEM=()
    PC_CUR=-1
    PC_SECTIONS_PLANNED="Checking OS|Checking PodShift|Checking network|Checking packages|Checking security and clashes"
    PC_SKIPPED=0
    PC_INSTALLED="no"
}

# ---------- small helpers ----------

# @description: Prints the path of a system file, under PRECHECK_ROOT when the tests set it.
# @arg: $1 - absolute path of the file, for example /etc/os-release.
# @stdout: the path, without a trailing newline.
# @exitcode: 0 always.
pc_path() {
    printf '%s%s' "${PC_ROOT}" "$1"
}

# @description: Tells whether a command exists.
# @arg: $1 - name of the command.
# @exitcode: 0 if the command exists, 1 otherwise.
pc_has() {
    command -v "$1" >/dev/null 2>&1
}

# @description: Runs a command with a time limit when the timeout tool exists, and without one otherwise.
# @arg: $1 - time limit in seconds.
# @arg: $2 - the command, followed by its arguments.
# @stdout: whatever the command prints.
# @stderr: whatever the command prints to standard error.
# @exitcode: the exit code of the command, 124 if timeout stopped it.
pc_run() {
    local secs
    secs="$1"
    shift
    if [ "${PC_TIMEOUT}" = "yes" ]; then
        timeout "${secs}" "$@"
    else
        "$@"
    fi
}

# @description: Prints one value from os-release, without quotes.
# @details:
#   Reads /etc/os-release, or /usr/lib/os-release when the first is missing, both under PC_ROOT.
#   Prints nothing when neither file can be read or the key is missing.
# @arg: $1 - the key, for example ID or VERSION_ID.
# @stdout: the value, or nothing.
# @exitcode: 0 always.
pc_osr() {
    local file
    file="$(pc_path /etc/os-release)"
    [ -r "${file}" ] || file="$(pc_path /usr/lib/os-release)"
    [ -r "${file}" ] || return 0
    grep "^$1=" "${file}" 2>/dev/null | head -n 1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'\$//"
}

# @description: Tells whether one dotted version is equal to or newer than another.
# @details:
#   Parts are split on dots and dashes. Only the leading digits of each part count, so
#   6.0.1-1.fc45 works. A missing part counts as 0.
# @arg: $1 - the version to test.
# @arg: $2 - the version to compare it with.
# @exitcode: 0 if $1 is equal to or newer than $2, 1 otherwise.
pc_ver_ge() {
    local a b x y
    a="$1"
    b="$2"
    while [ -n "${a}" ] || [ -n "${b}" ]; do
        x="${a%%[.-]*}"
        y="${b%%[.-]*}"
        if [ "${x}" = "${a}" ]; then a=""; else a="${a#*[.-]}"; fi
        if [ "${y}" = "${b}" ]; then b=""; else b="${b#*[.-]}"; fi
        x="${x%%[!0-9]*}"
        y="${y%%[!0-9]*}"
        x=$((10#${x:-0}))
        y=$((10#${y:-0}))
        [ "${x}" -gt "${y}" ] && return 0
        [ "${x}" -lt "${y}" ] && return 1
    done
    return 0
}

# @description: Prints text in a colour in interactive mode, and plain otherwise.
# @arg: $1 - ANSI colour code, for example 32 for green.
# @arg: $2 - the text.
# @stdout: the text, coloured in interactive mode, without a trailing newline.
# @exitcode: 0 always.
pc_c() {
    if [ "${PC_MODE}" = "interactive" ]; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

# @description: Prints a printf format and its arguments unless the output is JSON.
# @arg: $1 - the printf format.
# @arg: $2 - the values for the format, as many as it needs.
# @stdout: the formatted text, or nothing in JSON mode.
# @exitcode: 0 in JSON mode, otherwise the exit code of printf.
pc_say() {
    [ "${PC_JSON}" = "yes" ] && return 0
    printf "$@"
}

# @description: Prints the icon for a check status.
# @arg: $1 - the status: ok, warn, block, skip, or anything else for info.
# @stdout: one icon, coloured in interactive mode.
# @exitcode: 0 always.
pc_icon() {
    case "$1" in
        ok) pc_c 32 "✔" ;;
        warn) pc_c 33 "⚠" ;;
        block) pc_c 31 "✘" ;;
        skip) pc_c 90 "○" ;;
        *) pc_c 36 "ℹ" ;;
    esac
}

# @description: Prints a string as a quoted JSON string.
# @details:
#   Escapes backslashes, double quotes, newlines and tabs, and drops carriage returns.
# @arg: $1 - the string.
# @stdout: the JSON string with its quotes, without a trailing newline.
# @exitcode: 0 always.
pc_json_str() {
    local s
    s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\r'/}"
    printf '"%s"' "${s}"
}

# ---------- output blocks ----------

# @description: Prints a block heading such as System or a section title, coloured in interactive mode.
# @arg: $1 - the heading text.
# @stdout: the heading line after an empty line, or nothing in JSON mode.
# @exitcode: 0 always.
pc_heading() {
    pc_say '\n%s %s\n' "$(pc_c '1;35' "▶")" "$(pc_c '1;36' "$1")"
}

# @description: Starts a section, records it for the Summary and prints its header and Progress label.
# @arg: $1 - the section title, for example Checking OS.
# @stdout: the section header and the Progress label, or nothing in JSON mode.
# @exitcode: 0 always.
pc_section() {
    PC_CUR=${PC_S_N}
    PC_S_TITLE[PC_S_N]="$1"
    PC_S_STATUS[PC_S_N]="ok"
    PC_S_PROBLEM[PC_S_N]=""
    PC_S_N=$((PC_S_N + 1))
    pc_heading "$1"
    pc_say '\n    Progress:\n'
}

# @description: Records one check in the current section and prints its line.
# @details:
#   A block makes the section blocked, and a warn makes an ok section warned. The first
#   problem's name is kept for the Summary. Each skip adds to PC_SKIPPED.
# @arg: $1 - the status: ok, warn, block, skip or info.
# @arg: $2 - the check name.
# @arg: $3 - optional short note, shown in brackets.
# @arg: $4 - optional detail lines, shown indented under the check.
# @stdout: the check line and its detail lines, or nothing in JSON mode.
# @exitcode: 0 always.
pc_result() {
    local status name note detail cur
    status="$1"
    name="$2"
    note="${3:-}"
    detail="${4:-}"
    PC_R_SECTION[PC_N]="${PC_S_TITLE[PC_CUR]}"
    PC_R_STATUS[PC_N]="${status}"
    PC_R_NAME[PC_N]="${name}"
    PC_R_NOTE[PC_N]="${note}"
    PC_R_DETAIL[PC_N]="${detail}"
    PC_N=$((PC_N + 1))
    cur="${PC_S_STATUS[PC_CUR]}"
    case "${status}" in
        block)
            PC_S_STATUS[PC_CUR]="block"
            [ -n "${PC_S_PROBLEM[PC_CUR]}" ] && [ "${cur}" = "block" ] || PC_S_PROBLEM[PC_CUR]="${name}"
            ;;
        warn)
            if [ "${cur}" = "ok" ]; then
                PC_S_STATUS[PC_CUR]="warn"
                PC_S_PROBLEM[PC_CUR]="${name}"
            fi
            ;;
        skip) PC_SKIPPED=$((PC_SKIPPED + 1)) ;;
    esac
    pc_say '        %s %s%s\n' "$(pc_icon "${status}")" "${name}" "${note:+ [${note}]}"
    if [ -n "${detail}" ]; then
        pc_say '%s\n' "${detail}" | sed 's/^/            /'
    fi
}

# @description: Ends the current section with its Verdict.
# @stdout: the Verdict block, or nothing in JSON mode.
# @exitcode: 0 if the section has no blocker, 1 otherwise.
pc_section_end() {
    local status text
    status="${PC_S_STATUS[PC_CUR]}"
    case "${status}" in
        ok) text="Passed" ;;
        warn) text="Passed with warnings. Read them before you install." ;;
        block) text="Blocker found. The checks stop here." ;;
    esac
    [ "${PC_S_TITLE[PC_CUR]}" = "Checking PodShift" ] && [ "${PC_INSTALLED}" = "yes" ] && status="info" \
        && text="PodShift is already installed. The install checks are not needed."
    pc_say '\n    Verdict:\n        %s %s\n' "$(pc_icon "${status}")" "${text}"
    [ "${status}" != "block" ]
}

# ---------- phase 1: gather ----------

# @description: Prints the total memory in GiB.
# @details:
#   Reads MemTotal from /proc/meminfo, or hw.memsize from sysctl on macOS.
# @stdout: the memory, for example 7.7 GiB, or unknown.
# @exitcode: 0 always.
pc_get_memory() {
    local kb bytes
    kb="$(awk '/^MemTotal:/ { print $2; exit }' "$(pc_path /proc/meminfo)" 2>/dev/null)"
    if [ -z "${kb}" ] && pc_has sysctl; then
        bytes="$(sysctl -n hw.memsize 2>/dev/null)"
        [ -n "${bytes}" ] && kb=$((bytes / 1024))
    fi
    if [ -n "${kb}" ]; then
        awk -v k="${kb}" 'BEGIN { printf "%.1f GiB", k / 1048576 }'
    else
        printf 'unknown'
    fi
}

# @description: Prints the free space on /, /var and /home.
# @stdout: one entry per existing folder, comma separated, for example / 20.1 GiB, or unknown.
# @exitcode: 0 always.
pc_get_disk() {
    local dir free out
    out=""
    for dir in / /var /home; do
        [ -d "${dir}" ] || continue
        free="$(df -Pk "${dir}" 2>/dev/null | awk 'NR == 2 { k = $4; if (k >= 1048576) printf "%.1f GiB", k / 1048576; else printf "%d MiB", k / 1024 }')"
        [ -n "${free}" ] || free="unknown"
        out="${out:+${out}, }${dir} ${free}"
    done
    printf '%s' "${out:-unknown}"
}

# @description: Prints the global IP addresses of the machine.
# @stdout: the addresses, comma separated, or unknown.
# @exitcode: 0 always.
pc_get_ips() {
    local ips
    ips=""
    if pc_has ip; then
        ips="$(ip -o addr show scope global 2>/dev/null | awk '{ sub(/\/.*/, "", $4); print $4 }' | tr '\n' ' ')"
    elif pc_has hostname; then
        ips="$(hostname -I 2>/dev/null)"
    fi
    ips="$(printf '%s' "${ips}" | awk '{ for (i = 1; i <= NF; i++) printf "%s%s", (i > 1 ? ", " : ""), $i }')"
    printf '%s' "${ips:-unknown}"
}

# @description: Prints whether /usr is writable, read-only or unknown.
# @details:
#   An image-based system (/run/ostree-booted exists) or a read-only mount of /usr (or of /
#   when /usr has no mount of its own) counts as read-only. As root on the real system, /usr
#   that root cannot write also counts as read-only.
# @stdout: read-only (image-based system), read-only (mounted read-only), read-only (not writable for root), writable or unknown.
# @exitcode: 0 always.
pc_get_usr_state() {
    local mounts opts
    if [ -e "$(pc_path /run/ostree-booted)" ]; then
        printf 'read-only (image-based system)'
        return 0
    fi
    mounts="$(pc_path /proc/mounts)"
    if [ -r "${mounts}" ]; then
        opts="$(awk '$2 == "/usr" { print $4; found = 1; exit } END { }' "${mounts}" 2>/dev/null)"
        [ -n "${opts}" ] || opts="$(awk '$2 == "/" { o = $4 } END { print o }' "${mounts}" 2>/dev/null)"
        case ",${opts}," in
            *,ro,*) printf 'read-only (mounted read-only)'; return 0 ;;
        esac
        if [ -z "${PC_ROOT}" ] && [ "${SYS_IS_ROOT}" = "yes" ] && [ ! -w /usr ]; then
            printf 'read-only (not writable for root)'
            return 0
        fi
        printf 'writable'
        return 0
    fi
    printf 'unknown'
}

# @description: Prints the version and release of an installed RPM package.
# @arg: $1 - the package name.
# @stdout: the version, for example 6.0.1-1.fc45, or nothing when rpm or the package is missing.
# @exitcode: 0 always.
pc_rpm_version() {
    pc_has rpm || return 0
    rpm -q --qf '%{VERSION}-%{RELEASE}\n' "$1" 2>/dev/null | grep -v 'not installed' | head -n 1
}

# @description: Prints the edition named by the installed fedora-release-identity-* package.
# @details:
#   Fedora installs exactly one identity package, for example fedora-release-identity-basic on
#   cloud images or fedora-release-identity-workstation on Workstation. Only rpm is asked.
# @stdout: the part after fedora-release-identity-, for example basic or workstation, or nothing.
# @exitcode: 0 always.
pc_identity_edition() {
    local name
    pc_has rpm || return 0
    name="$(rpm -qa --qf '%{NAME}\n' 'fedora-release-identity-*' 2>/dev/null | head -n 1)"
    case "${name}" in
        fedora-release-identity-?*) printf '%s' "${name#fedora-release-identity-}" ;;
    esac
    return 0
}

# @description: Prints one value from cloud-init query, with a time limit and no input.
# @details:
#   Only called when cloud-init is on PATH, so a missing command never starts a
#   command-not-found prompt. cloud-init reads its local instance data and makes no network call.
# @arg: $1 - the key, for example v1.cloud_name.
# @stdout: the first line of the value, or nothing when the query fails; pc_cloud_value drops null.
# @exitcode: 0 always.
pc_cloud_query() {
    pc_run 10 cloud-init query "$1" </dev/null 2>/dev/null | head -n 1
}

# @description: Prints one string value from the v1 block of cloud-init's instance-data.json.
# @details:
#   Reads /run/cloud-init/instance-data.json (0644) under PC_ROOT with awk, no jq. cloud-init
#   writes it one key per line, so only lines directly inside "v1" count, by counting the
#   brackets. A null, a number or a missing key gives nothing.
# @arg: $1 - the key inside v1, for example cloud_name.
# @stdout: the value, or nothing.
# @exitcode: 0 always.
pc_instance_data_v1() {
    local file
    file="$(pc_path /run/cloud-init/instance-data.json)"
    [ -r "${file}" ] || return 0
    awk -v key="$1" '
        !inv { if ($0 ~ /"v1"[[:space:]]*:[[:space:]]*\{[[:space:]]*$/) { inv = 1; depth = 1 }; next }
        {
            if (depth == 1 && match($0, "^[[:space:]]*\"" key "\"[[:space:]]*:[[:space:]]*\"[^\"]*\"")) {
                s = substr($0, RSTART, RLENGTH)
                sub(/^[^:]*:[[:space:]]*"/, "", s)
                sub(/"$/, "", s)
                print s
                exit
            }
            line = $0; o = gsub(/[[{]/, "", line)
            line = $0; c = gsub(/[]}]/, "", line)
            depth += o - c
            if (depth <= 0) exit
        }' "${file}" 2>/dev/null
}

# @description: Prints a cloud name or zone, or nothing for an empty, none, unknown or null value.
# @arg: $1 - the value.
# @stdout: the value without spaces at either end, or nothing.
# @exitcode: 0 always.
pc_cloud_value() {
    local v
    v="$(printf '%s' "$1" | head -n 1 | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    case "${v}" in
        null | None | none | unknown) v="" ;;
    esac
    printf '%s' "${v}"
}

# @description: Gathers the cloud name and zone into SYS_CLOUD_*, from cloud-init only.
# @details:
#   Name order: /run/cloud-init/cloud-id, v1.cloud_name in instance-data.json, then cloud-init
#   query (only when cloud-init is installed). Without any of these, there is no cloud name.
#   Zone: v1.availability_zone in instance-data.json, then cloud-init query.
#   No metadata service is queried over the network.
# @exitcode: 0 always.
pc_gather_cloud() {
    local file
    SYS_CLOUD_NAME=""
    SYS_CLOUD_ZONE=""
    SYS_CLOUD_SOURCE="none"
    file="$(pc_path /run/cloud-init/cloud-id)"
    if [ -r "${file}" ]; then
        SYS_CLOUD_NAME="$(pc_cloud_value "$(cat "${file}" 2>/dev/null)")"
        [ -n "${SYS_CLOUD_NAME}" ] && SYS_CLOUD_SOURCE="cloud-id"
    fi
    if [ -z "${SYS_CLOUD_NAME}" ]; then
        SYS_CLOUD_NAME="$(pc_cloud_value "$(pc_instance_data_v1 cloud_name)")"
        [ -n "${SYS_CLOUD_NAME}" ] && SYS_CLOUD_SOURCE="instance-data"
    fi
    if [ -z "${SYS_CLOUD_NAME}" ] && pc_has cloud-init; then
        SYS_CLOUD_NAME="$(pc_cloud_value "$(pc_cloud_query v1.cloud_name)")"
        [ -n "${SYS_CLOUD_NAME}" ] && SYS_CLOUD_SOURCE="cloud-init"
    fi
    if [ -n "${SYS_CLOUD_NAME}" ]; then
        SYS_CLOUD_ZONE="$(pc_cloud_value "$(pc_instance_data_v1 availability_zone)")"
        if [ -z "${SYS_CLOUD_ZONE}" ] && pc_has cloud-init; then
            SYS_CLOUD_ZONE="$(pc_cloud_value "$(pc_cloud_query v1.availability_zone)")"
        fi
    fi
    return 0
}

# @description: Gathers the cloud-init state and whether user data exists into SYS_CI_*, without reading it.
# @details:
#   Installed means the cloud-init command, /etc/cloud or /run/cloud-init exists. Then, in order:
#   disabled (/etc/cloud/cloud-init.disabled or /run/cloud-init/disabled), ran (boot-finished in
#   /var/lib/cloud/instance), enabled (/run/cloud-init/enabled), otherwise installed.
#   User data is a size test on /var/lib/cloud/instance/user-data.txt. When the folder cannot
#   be searched, it is unknown.
# @exitcode: 0 always.
pc_gather_cloud_init() {
    local inst
    inst="$(pc_path /var/lib/cloud/instance)"
    if ! pc_has cloud-init && [ ! -d "$(pc_path /etc/cloud)" ] && [ ! -d "$(pc_path /run/cloud-init)" ]; then
        SYS_CI_STATE="not_installed"
    elif [ -e "$(pc_path /etc/cloud/cloud-init.disabled)" ] || [ -e "$(pc_path /run/cloud-init/disabled)" ]; then
        SYS_CI_STATE="disabled"
    elif [ -e "${inst}/boot-finished" ]; then
        SYS_CI_STATE="ran"
    elif [ -e "$(pc_path /run/cloud-init/enabled)" ]; then
        SYS_CI_STATE="enabled"
    else
        SYS_CI_STATE="installed"
    fi
    if [ -s "${inst}/user-data.txt" ]; then
        SYS_CI_USER_DATA="true"
    elif [ -e "${inst}/user-data.txt" ] || [ ! -d "${inst}" ] || [ -x "${inst}" ]; then
        SYS_CI_USER_DATA="false"
    else
        SYS_CI_USER_DATA="unknown"
    fi
    return 0
}

# @description: Prints one DMI value from /sys/class/dmi/id, skipping firmware placeholders.
# @arg: $1 - the file name, for example sys_vendor or product_name.
# @stdout: the value without spaces at either end, or nothing.
# @exitcode: 0 always.
pc_dmi() {
    local v low
    v="$(head -n 1 "$(pc_path "/sys/class/dmi/id/$1")" 2>/dev/null | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    low="$(printf '%s' "${v}" | tr 'A-Z' 'a-z')"
    case "${low}" in
        "to be filled by o.e.m." | "default string" | "system manufacturer" | "system product name" | "not specified" | "not applicable" | "o.e.m." | "oem" | "none")
            v="" ;;
    esac
    printf '%s' "${v}"
}

# @description: Gathers all system facts into the SYS_* variables.
# @details:
#   Covers the OS, edition, install type, kernel, architecture, both Bash versions, CPUs,
#   memory, disk, virtualisation, hardware, the cloud and cloud-init, hostname, IP addresses,
#   the network, SELinux, root, /usr, the installed PodShift and Podman versions and whether
#   the PodShift Copr repo is enabled.
# @exitcode: 0 always.
pc_gather() {
    local uid
    SYS_KERNEL_NAME="$(uname -s 2>/dev/null)"
    SYS_OS_ID="$(pc_osr ID)"
    SYS_OS_NAME="$(pc_osr PRETTY_NAME)"
    SYS_OS_VERSION="$(pc_osr VERSION_ID)"
    SYS_OS_VARIANT_ID="$(pc_osr VARIANT_ID)"
    if [ -z "${SYS_OS_ID}" ] && [ "${SYS_KERNEL_NAME}" = "Darwin" ]; then
        SYS_OS_ID="macos"
        SYS_OS_VERSION="$(sw_vers -productVersion 2>/dev/null)"
        SYS_OS_NAME="macOS ${SYS_OS_VERSION}"
    fi
    [ -n "${SYS_OS_NAME}" ] || SYS_OS_NAME="${SYS_OS_ID:-unknown} ${SYS_OS_VERSION}"
    SYS_KERNEL="$(uname -r 2>/dev/null)"
    SYS_ARCH="$(uname -m 2>/dev/null)"
    SYS_BASH_VERSION="${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}"
    # The Bash PodShift uses: /bin/bash runs its RPM scripts.
    SYS_SYSTEM_BASH="$(pc_path /bin/bash)"
    [ -x "${SYS_SYSTEM_BASH}" ] || SYS_SYSTEM_BASH="$(command -v bash 2>/dev/null)"
    SYS_SYSTEM_BASH_VERSION=""
    [ -n "${SYS_SYSTEM_BASH}" ] && SYS_SYSTEM_BASH_VERSION="$("${SYS_SYSTEM_BASH}" -c 'printf "%s.%s.%s" "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}" "${BASH_VERSINFO[2]}"' 2>/dev/null)"
    SYS_CPU="$(getconf _NPROCESSORS_ONLN 2>/dev/null)"
    [ -n "${SYS_CPU}" ] || SYS_CPU="unknown"
    SYS_MEMORY="$(pc_get_memory)"
    SYS_DISK="$(pc_get_disk)"
    SYS_VIRT="unknown"
    if pc_has systemd-detect-virt; then
        SYS_VIRT="$(systemd-detect-virt 2>/dev/null)"
        [ -n "${SYS_VIRT}" ] || SYS_VIRT="unknown"
        [ "${SYS_VIRT}" = "none" ] && SYS_VIRT="none (bare metal)"
    fi
    SYS_HOSTNAME="$(uname -n 2>/dev/null)"
    SYS_IPS="$(pc_get_ips)"
    pc_gather_network
    if pc_has getenforce; then
        SYS_SELINUX="$(getenforce 2>/dev/null | tr 'A-Z' 'a-z')"
    elif [ -r "$(pc_path /sys/fs/selinux/enforce)" ]; then
        if [ "$(cat "$(pc_path /sys/fs/selinux/enforce)" 2>/dev/null)" = "1" ]; then SYS_SELINUX="enforcing"; else SYS_SELINUX="permissive"; fi
    fi
    [ -n "${SYS_SELINUX:-}" ] || SYS_SELINUX="not available"
    uid="$(id -u 2>/dev/null)"
    SYS_USER="$(id -un 2>/dev/null)"
    if [ "${uid}" = "0" ]; then SYS_IS_ROOT="yes"; else SYS_IS_ROOT="no"; fi
    SYS_USR_STATE="$(pc_get_usr_state)"
    SYS_PODSHIFT_VERSION="$(pc_rpm_version podshift)"
    SYS_PODMAN_VERSION="$(pc_rpm_version podman)"
    if [ -z "${SYS_PODMAN_VERSION}" ] && pc_has podman; then
        SYS_PODMAN_VERSION="$(podman --version 2>/dev/null | awk '{ print $NF }')"
    fi
    # Edition from the fedora-release-identity-* package, then VARIANT_ID, then the boot target.
    SYS_EDITION_NAME="$(pc_identity_edition)"
    SYS_EDITION_SOURCE="identity-package"
    if [ -z "${SYS_EDITION_NAME}" ]; then
        SYS_EDITION_NAME="${SYS_OS_VARIANT_ID}"
        SYS_EDITION_SOURCE="os-release"
    fi
    [ -n "${SYS_EDITION_NAME}" ] || SYS_EDITION_SOURCE="none"
    case "${SYS_EDITION_NAME}" in
        basic) SYS_EDITION_TEXT="none (basic identity)" ;;
        "") SYS_EDITION_TEXT="not set" ;;
        *) SYS_EDITION_TEXT="${SYS_EDITION_NAME}" ;;
    esac
    SYS_EDITION="unknown"
    SYS_EDITION_WHY=""
    case "${SYS_EDITION_NAME}" in
        server | cloud | container | iot | coreos)
            SYS_EDITION="server" ;;
        workstation | kde | budgie | cinnamon | cosmic | i3 | lxde | lxqt | mate | miracle | sway | xfce | silverblue | kinoite | sericea | onyx)
            SYS_EDITION="desktop"; SYS_EDITION_WHY="desktop edition" ;;
    esac
    SYS_DEFAULT_TARGET=""
    pc_has systemctl && SYS_DEFAULT_TARGET="$(systemctl get-default 2>/dev/null)"
    if [ "${SYS_EDITION}" != "desktop" ] && [ "${SYS_DEFAULT_TARGET}" = "graphical.target" ]; then
        SYS_EDITION="desktop"
        SYS_EDITION_WHY="boots to a graphical desktop"
    fi
    pc_gather_cloud
    pc_gather_cloud_init
    SYS_HW_VENDOR="$(pc_dmi sys_vendor)"
    SYS_HW_PRODUCT="$(pc_dmi product_name)"
    # Install type: same rule as is-install-type-desktop (the flag file exists).
    if [ -e "$(pc_path "${PC_DESKTOP_FLAG}")" ]; then SYS_INSTALL_TYPE="desktop"; else SYS_INSTALL_TYPE="server"; fi
    if [ -f "$(pc_path "${PC_COPR_REPO_FILE}")" ] && grep -q '^enabled *= *1' "$(pc_path "${PC_COPR_REPO_FILE}")" 2>/dev/null; then
        SYS_COPR_ENABLED="yes"
    else
        SYS_COPR_ENABLED="no"
    fi
}

# @description: Prints the network backend, the same way as PodShift's nw-backend.
# @stdout: NetworkManager, systemd-networkd, none, or unknown when systemctl is missing.
# @exitcode: 0 always.
pc_nw_backend() {
    if ! pc_has systemctl; then
        printf 'unknown'
    elif systemctl is-active --quiet NetworkManager 2>/dev/null; then
        printf 'NetworkManager'
    elif systemctl is-active --quiet systemd-networkd 2>/dev/null; then
        printf 'systemd-networkd'
    else
        printf 'none'
    fi
}

# @description: Prints the device and gateway of the first default route, IPv4 or with -6 IPv6.
# @details:
#   Reads ip route show default and picks the words after dev and via, so a route without a
#   gateway still gives its device. PodShift's nw-device and nw-gateway read the same IPv4 route.
# @arg: $1 - optional -6 for the IPv6 default route.
# @stdout: the device and the gateway separated by a space, the device alone, or nothing.
# @exitcode: 0 always.
pc_nw_route() {
    pc_has ip || return 0
    # shellcheck disable=SC2086
    pc_run 10 ip ${1:-} route show default 2>/dev/null \
        | awk 'NR == 1 { d = ""; g = ""; for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); if ($i == "via") g = $(i + 1) } if (d != "") print d (g != "" ? " " g : ""); exit }'
}

# @description: Prints the global IPv4 addresses of one device.
# @arg: $1 - the device, for example eth0.
# @stdout: the addresses, comma separated, or nothing.
# @exitcode: 0 always.
pc_nw_ipv4() {
    [ -n "$1" ] && pc_has ip || return 0
    pc_run 10 ip -4 -o addr show scope global dev "$1" 2>/dev/null \
        | awk '$3 == "inet" { sub(/\/.*/, "", $4); printf "%s%s", (n++ ? ", " : ""), $4 }'
}

# @description: Gathers the network facts into the SYS_NW_* variables, only reading.
# @details:
#   Mirrors PodShift's nw-backend, nw-connection, nw-mode and nw-device. The connection is the
#   first active nmcli connection that is not lo. A name of the form <initializer>-<device>
#   or <initializer> <device> (cloud-init uses a space),
#   with cloud-init, NetworkManager or systemd-networkd as the initializer, is split into its
#   parts. Without an IPv4 default route, the IPv6 one is read, to tell IPv6 only from no route.
#   It also notes whether PodShift's default nmconnection file exists, using only a -e test.
#   A missing nmcli or ip leaves the matching facts empty or unknown.
# @exitcode: 0 always.
pc_gather_network() {
    local route init
    SYS_NW_BACKEND="$(pc_nw_backend)"
    SYS_NW_HAS_NMCLI="no"
    pc_has nmcli && SYS_NW_HAS_NMCLI="yes"
    SYS_NW_HAS_IP="no"
    pc_has ip && SYS_NW_HAS_IP="yes"
    SYS_NW_CONN=""
    SYS_NW_INITIALIZER=""
    SYS_NW_CONN_DEVICE=""
    SYS_NW_METHOD="unknown"
    if [ "${SYS_NW_HAS_NMCLI}" = "yes" ]; then
        SYS_NW_CONN="$(pc_run 15 nmcli -t -f NAME connection show --active 2>/dev/null | grep -v '^lo$' | head -n 1)"
        if [ -n "${SYS_NW_CONN}" ]; then
            SYS_NW_METHOD="$(pc_run 15 nmcli -t -f ipv4.method connection show "${SYS_NW_CONN}" 2>/dev/null | head -n 1 | cut -d: -f2-)"
            [ -n "${SYS_NW_METHOD}" ] || SYS_NW_METHOD="unknown"
        fi
    fi
    for init in cloud-init NetworkManager systemd-networkd; do
        case "${SYS_NW_CONN}" in
            "${init}"-?* | "${init}"\ ?*)
                SYS_NW_INITIALIZER="${init}"
                SYS_NW_CONN_DEVICE="${SYS_NW_CONN#"${init}"?}"
                break ;;
        esac
    done
    SYS_NW_CONN_FILE="no"
    [ -e "$(pc_path "${PC_NW_CONN_DIR}/${PC_NW_DEFAULT_CONN}.nmconnection")" ] && SYS_NW_CONN_FILE="yes"
    SYS_NW_ROUTE_FAMILY="ipv4"
    route="$(pc_nw_route)"
    if [ -z "${route}" ]; then
        route="$(pc_nw_route -6)"
        SYS_NW_ROUTE_FAMILY="ipv6"
    fi
    [ -n "${route}" ] || SYS_NW_ROUTE_FAMILY=""
    SYS_NW_ROUTE_DEV="${route%% *}"
    SYS_NW_GATEWAY=""
    [ "${route}" != "${SYS_NW_ROUTE_DEV}" ] && SYS_NW_GATEWAY="${route#* }"
    SYS_NW_IPV4="$(pc_nw_ipv4 "${SYS_NW_ROUTE_DEV}")"
    return 0
}

# ---------- phase 2: show ----------

# @description: Prints one line of the System block.
# @arg: $1 - the label.
# @arg: $2 - the value.
# @stdout: the label and value, or nothing in JSON mode.
# @exitcode: 0 always.
pc_fact() {
    pc_say '        %-16s %s\n' "$1" "$2"
}

# @description: Prints the System block with the gathered facts.
# @stdout: the System header and one line per fact, or nothing in JSON mode.
# @exitcode: 0 always.
pc_show_system() {
    local who edition itype nwb conn method ipv4 cloud hw ci
    pc_heading "System"
    pc_say '\n    Facts:\n'
    if [ "${SYS_IS_ROOT}" = "yes" ]; then who="root"; else who="${SYS_USER:-unknown} (not root, some checks are skipped)"; fi
    edition="${SYS_EDITION_TEXT}"
    [ "${SYS_EDITION_WHY}" = "boots to a graphical desktop" ] && edition="${edition} (${SYS_EDITION_WHY})"
    cloud="${SYS_CLOUD_NAME:-none detected}"
    [ -n "${SYS_CLOUD_ZONE}" ] && cloud="${cloud} [${SYS_CLOUD_ZONE}]"
    hw="${SYS_HW_VENDOR}${SYS_HW_VENDOR:+${SYS_HW_PRODUCT:+ }}${SYS_HW_PRODUCT}"
    [ -n "${hw}" ] || hw="unknown"
    case "${SYS_CI_STATE}" in
        not_installed) ci="not installed" ;;
        enabled) ci="enabled, not run yet" ;;
        installed) ci="installed, not enabled" ;;
        *) ci="${SYS_CI_STATE}" ;;
    esac
    [ "${SYS_CI_USER_DATA}" = "true" ] && ci="${ci}, user data present"
    itype="${SYS_INSTALL_TYPE}"
    if [ "${SYS_INSTALL_TYPE}" = "desktop" ]; then itype="desktop (${PC_DESKTOP_FLAG} exists)"; else itype="server (no ${PC_DESKTOP_FLAG})"; fi
    case "${SYS_NW_BACKEND}" in
        NetworkManager | systemd-networkd) nwb="${SYS_NW_BACKEND} (active)" ;;
        unknown) nwb="unknown (systemctl not found)" ;;
        *) nwb="${SYS_NW_BACKEND}" ;;
    esac
    if [ -n "${SYS_NW_INITIALIZER}" ]; then
        conn="${SYS_NW_CONN} [initializer ${SYS_NW_INITIALIZER}, device ${SYS_NW_CONN_DEVICE}]"
    elif [ -n "${SYS_NW_CONN}" ]; then
        conn="${SYS_NW_CONN}"
    elif [ "${SYS_NW_HAS_NMCLI}" = "yes" ]; then
        conn="none"
    else
        conn="unknown (nmcli not found)"
    fi
    case "${SYS_NW_METHOD}" in
        auto) method="auto (DHCP)" ;;
        *) method="${SYS_NW_METHOD}" ;;
    esac
    ipv4="${SYS_NW_IPV4:-none}"
    [ "${SYS_NW_HAS_IP}" = "yes" ] || ipv4="unknown (ip not found)"
    pc_fact "OS" "${SYS_OS_NAME}"
    pc_fact "Edition" "${edition}"
    pc_fact "Install type" "${itype}"
    pc_fact "Kernel" "${SYS_KERNEL:-unknown}"
    pc_fact "Architecture" "${SYS_ARCH:-unknown}"
    pc_fact "Bash" "${SYS_BASH_VERSION} (running), ${SYS_SYSTEM_BASH_VERSION:-unknown} (${SYS_SYSTEM_BASH:-no bash found})"
    pc_fact "CPUs" "${SYS_CPU}"
    pc_fact "Memory" "${SYS_MEMORY}"
    pc_fact "Disk free" "${SYS_DISK}"
    pc_fact "Virtualisation" "${SYS_VIRT}"
    pc_fact "Hardware" "${hw}"
    pc_fact "Cloud" "${cloud}"
    pc_fact "Cloud-init" "${ci}"
    pc_fact "Hostname" "${SYS_HOSTNAME:-unknown}"
    pc_fact "IP addresses" "${SYS_IPS}"
    pc_fact "Network backend" "${nwb}"
    pc_fact "Connection" "${conn}"
    pc_fact "IPv4 method" "${method}"
    pc_fact "Default route" "$(pc_nw_route_text)"
    pc_fact "Global IPv4" "${ipv4}"
    pc_fact "SELinux" "${SYS_SELINUX}"
    pc_fact "/usr" "${SYS_USR_STATE}"
    pc_fact "Running as" "${who}"
    pc_fact "PodShift" "${SYS_PODSHIFT_VERSION:-not installed}"
    pc_fact "Podman" "${SYS_PODMAN_VERSION:-not installed}"
    pc_fact "PodShift Copr" "$([ "${SYS_COPR_ENABLED}" = "yes" ] && echo enabled || echo 'not enabled')"
}

# ---------- phase 3: validate ----------

# @description: Reads versions on stdin and prints the newest.
# @details:
#   Lines that do not start with a digit are skipped.
# @stdout: the newest version, without a trailing newline, or nothing.
# @exitcode: 0 always.
pc_newest_of() {
    local v best
    best=""
    while read -r v; do
        case "${v}" in [0-9]*) ;; *) continue ;; esac
        if [ -z "${best}" ] || ! pc_ver_ge "${best}" "${v}"; then best="${v}"; fi
    done
    printf '%s' "${best}"
}

# @description: Prints the newest version dnf offers for a package.
# @arg: $1 - the package name.
# @arg: $2 - optional repository ID to limit the query to.
# @stdout: the version and release, or nothing when dnf gives no answer.
# @exitcode: 1 if dnf is missing, 0 otherwise.
pc_dnf_newest() {
    local repo_args
    pc_has dnf || return 1
    repo_args=""
    [ -n "${2:-}" ] && repo_args="--repo=$2"
    # shellcheck disable=SC2086
    LC_ALL=C pc_run 180 dnf repoquery --quiet --latest-limit=1 --queryformat='%{version}-%{release}\n' ${repo_args} "$1" 2>/dev/null \
        | pc_newest_of
}

# @description: Runs the Checking OS section: Bash, Fedora, the Fedora version and the edition or install type.
# @stdout: the section with its check lines and Verdict, or nothing in JSON mode.
# @exitcode: 0 if there is no blocker, 1 on a blocker.
pc_check_os() {
    local reason
    pc_section "Checking OS"
    pc_result ok "Bash can run this check" "Bash ${SYS_BASH_VERSION}"
    if [ "${SYS_OS_ID}" != "fedora" ]; then
        case "${SYS_OS_ID}" in
            rhel | centos | almalinux | rocky | ol)
                reason="PodShift targets Fedora, not RHEL or its rebuilds." ;;
            debian | ubuntu | linuxmint | pop)
                reason="PodShift targets Fedora. Debian and Ubuntu use AppArmor instead of SELinux and ship an older Podman." ;;
            macos)
                reason="This is macOS. PodShift installs on a Fedora server, desktop or VM." ;;
            "")
                reason="/etc/os-release was not found, so the system is unknown." ;;
            *)
                reason="PodShift installs only on Fedora." ;;
        esac
        pc_result block "OS is Fedora" "found ${SYS_OS_NAME}" "${reason}
Why Fedora: ${PC_DOCS}/design-choices.md#fedora-server"
        pc_section_end
        return 1
    fi
    pc_result ok "OS is Fedora"
    case "${SYS_OS_VERSION}" in
        '' | *[!0-9]*)
            pc_result block "Fedora ${PC_MIN_FEDORA} or newer" "version ${SYS_OS_VERSION:-unknown}" "VERSION_ID in /etc/os-release is not a number."
            pc_section_end
            return 1 ;;
    esac
    if [ "${SYS_OS_VERSION}" -lt "${PC_MIN_FEDORA}" ]; then
        pc_result block "Fedora ${PC_MIN_FEDORA} or newer" "found ${SYS_OS_VERSION}" "Upgrade to Fedora ${PC_MIN_FEDORA} or newer first. PodShift needs Podman 6, which comes with Fedora ${PC_MIN_FEDORA}."
        pc_section_end
        return 1
    fi
    pc_result ok "Fedora ${PC_MIN_FEDORA} or newer" "Fedora ${SYS_OS_VERSION}"
    if [ "${SYS_INSTALL_TYPE}" = "desktop" ]; then
        pc_result ok "Install type" "desktop install, ${PC_DESKTOP_FLAG} exists" "PodShift leaves the firewall, fail2ban and SSH login rules as they are."
    elif [ "${SYS_EDITION}" = "desktop" ]; then
        pc_result warn "Edition" "${SYS_EDITION_TEXT}, ${SYS_EDITION_WHY}" "This looks like a multi-purpose desktop machine. A server install hardens the whole machine:
it enables firewalld and fail2ban, sets SSH to key-only login, and opens ports 80, 81, 443, 1022 and 9090.
A dedicated server or VM is recommended. To try PodShift on this computer, create ${PC_DESKTOP_FLAG}
before you install, and the firewall, fail2ban and SSH login rules stay as they are."
    else
        pc_result ok "Edition" "${SYS_EDITION_TEXT}"
    fi
    pc_section_end
}

# @description: Runs the Checking PodShift section and, when PodShift is installed, compares it with the newest version.
# @stdout: the section with its check lines and Verdict, or nothing in JSON mode.
# @exitcode: 0 if PodShift is not installed, 1 if it is, which ends the checks with Installed.
pc_check_podshift() {
    local newest
    pc_section "Checking PodShift"
    if [ -z "${SYS_PODSHIFT_VERSION}" ]; then
        pc_result ok "PodShift is not installed yet"
        pc_section_end
        return 0
    fi
    PC_INSTALLED="yes"
    pc_result info "PodShift is installed" "${SYS_PODSHIFT_VERSION}"
    if [ "${SYS_COPR_ENABLED}" != "yes" ]; then
        pc_result skip "Newest version" "cannot check, the ${PC_COPR} Copr repo is not enabled" "It may have been installed from an RPM file. To update from Copr: sudo dnf copr enable -y ${PC_COPR}"
    else
        newest="$(pc_dnf_newest podshift "${PC_COPR_REPO_ID}")"
        if [ -z "${newest}" ]; then
            pc_result skip "Newest version" "cannot check, dnf could not read the Copr repo"
        elif [ "${newest}" = "${SYS_PODSHIFT_VERSION}" ] || pc_ver_ge "${SYS_PODSHIFT_VERSION}" "${newest}"; then
            pc_result ok "Newest version" "up to date, ${newest} is the newest for Fedora ${SYS_OS_VERSION}"
        else
            pc_result warn "Newest version" "update available: ${newest}" "To update: sudo podshift update-self"
        fi
    fi
    pc_result info "Health of this install" "run: sudo podshift health-check"
    pc_section_end
    return 1
}

# @description: Prints the default route for the System block and the network check.
# @stdout: for example eth0 via 192.0.2.1, eth0 via fe80::1 (IPv6 only), none, or unknown when ip is missing.
# @exitcode: 0 always.
pc_nw_route_text() {
    if [ "${SYS_NW_HAS_IP}" != "yes" ]; then
        printf 'unknown (ip not found)'
    elif [ -z "${SYS_NW_ROUTE_DEV}" ]; then
        printf 'none'
    else
        printf '%s%s' "${SYS_NW_ROUTE_DEV}" "${SYS_NW_GATEWAY:+ via ${SYS_NW_GATEWAY}}"
        [ "${SYS_NW_ROUTE_FAMILY}" = "ipv6" ] && printf ' (IPv6 only)'
    fi
    return 0
}

# @description: Runs the Checking network section: route, NetworkManager, DHCP, IPv4 and connection.
# @details:
#   Follows podshift network check: no default route at all is a blocker, and DHCP is a warning.
#   All checks are shown before the Verdict, so a blocker comes with the rest of the picture.
#   The connection name is only a note: PodShift's default is PODSHIFT_NW_INITIALIZER and
#   PODSHIFT_NW_DEVICE from runtime.conf, joined with a dash. It also matches when the active
#   name has a space instead, as cloud-init names it, or when the default nmconnection file exists.
# @stdout: the section with its check lines and Verdict, or nothing in JSON mode.
# @exitcode: 0 if there is no blocker, 1 when there is no default route.
pc_check_network() {
    local route noroute pin file cinote note
    pc_section "Checking network"
    noroute="no"
    route="$(pc_nw_route_text)"
    cinote=""
    [ "${SYS_CI_STATE}" = "ran" ] && cinote="
Cloud-init set up this network. Check your provider's docs before pinning the address."
    if [ "${SYS_NW_HAS_IP}" != "yes" ]; then
        pc_result warn "Default route" "cannot check, ip not found" "PodShift reads the default route and its addresses with ip, from the iproute package."
    elif [ -z "${SYS_NW_ROUTE_DEV}" ]; then
        noroute="yes"
        pc_result block "Default route" "none found" "The machine may have no path to the internet, so dnf cannot download PodShift.
podshift network check treats this as a failure. Fix the network first."
    else
        pc_result ok "Default route" "${route}"
    fi
    case "${SYS_NW_BACKEND}" in
        NetworkManager)
            pc_result ok "NetworkManager is active" ;;
        systemd-networkd)
            pc_result warn "NetworkManager is active" "no, only systemd-networkd is active" "PodShift reads its IP addresses with nmcli, and the install enables and starts NetworkManager.
NetworkManager and systemd-networkd can clash when both manage the network." ;;
        none)
            pc_result warn "NetworkManager is active" "no, neither NetworkManager nor systemd-networkd is active" "PodShift reads its IP addresses with nmcli, and the install enables and starts NetworkManager.
After the install, check the network with podshift network examine." ;;
        *)
            pc_result warn "NetworkManager is active" "cannot check, systemctl not found" ;;
    esac
    case "${SYS_NW_METHOD}" in
        manual)
            pc_result ok "IPv4 address is set manually" ;;
        auto)
            pc_result warn "IPv4 address comes from DHCP" "" "The IP address may change on reboot, and PodShift's TSV_NW1 to TSV_NW8 follow it.
After the install, podshift network examine shows how to pin it.${cinote}" ;;
        unknown)
            note="unknown, no active NetworkManager connection"
            [ "${SYS_NW_HAS_NMCLI}" != "yes" ] && note="cannot check, nmcli not found"
            pc_result info "IPv4 method" "${note}" ;;
        *)
            pc_result info "IPv4 method" "${SYS_NW_METHOD}" ;;
    esac
    if [ "${SYS_NW_HAS_IP}" != "yes" ]; then
        pc_result info "IPv4 address on the default device" "cannot check, ip not found"
    elif [ -z "${SYS_NW_ROUTE_DEV}" ]; then
        pc_result info "IPv4 address on the default device" "cannot check, no default route"
    elif [ -n "${SYS_NW_IPV4}" ]; then
        pc_result ok "IPv4 address on ${SYS_NW_ROUTE_DEV}" "${SYS_NW_IPV4}"
    else
        pc_result warn "IPv4 address on ${SYS_NW_ROUTE_DEV}" "none, IPv6 only" "PodShift's TSV_NW1 to TSV_NW8 hold IPv4 addresses, so it finds none to use here.
podshift network check also needs an IPv4 default route."
    fi
    pin="After the install, podshift network set can pin the right device."
    file="${PC_NW_DEFAULT_CONN}.nmconnection"
    if [ "${SYS_NW_CONN_FILE}" = "yes" ]; then
        pc_result ok "Connection name" "${SYS_NW_CONN:+${SYS_NW_CONN}, }file ${file}, PodShift's default"
    elif [ -n "${SYS_NW_CONN}" ] && { [ "${SYS_NW_CONN}" = "${PC_NW_DEFAULT_CONN}" ] || [ "${SYS_NW_CONN}" = "${PC_NW_DEFAULT_INIT} ${PC_NW_DEFAULT_DEV}" ]; }; then
        pc_result ok "Connection name" "${SYS_NW_CONN}, PodShift's default"
    elif [ -z "${SYS_NW_CONN}" ]; then
        note="no active connection"
        [ "${SYS_NW_HAS_NMCLI}" != "yes" ] && note="cannot check, nmcli not found"
        pc_result info "Connection name" "${note}" "PodShift's default is ${PC_NW_DEFAULT_CONN}. Without it, PodShift falls back to the live addresses.
${pin}"
    else
        pc_result info "Connection name" "${SYS_NW_CONN}, PodShift's default is ${PC_NW_DEFAULT_CONN}" "PodShift falls back to the live addresses.
${pin}"
    fi
    pc_section_end
    [ "${noroute}" = "no" ]
}

# @description: Prints the HTTP status code a URL answers with.
# @arg: $1 - the URL.
# @stdout: the HTTP code, 000 when there is no answer.
# @exitcode: 0 always.
pc_url_code() {
    LC_ALL=C pc_run 15 curl -sS -o /dev/null --max-time 10 -w '%{http_code}' "$1" 2>/dev/null || true
}

# @description: Runs a dnf dry run of PodShift's packages as root and records the result.
# @details:
#   Without root the check is recorded as skipped. The package list is PC_REQUIRES, plus
#   podshift when the Copr repo is enabled. dnf runs with --assumeno, so nothing is installed.
# @stdout: the check line, or nothing in JSON mode.
# @exitcode: 0 if the packages resolve, the check is skipped or the result is unclear, 1 on a blocker.
pc_check_dry_run() {
    local pkgs out rc problems check
    check="dnf dry run of PodShift's packages"
    if [ "${SYS_IS_ROOT}" != "yes" ]; then
        pc_result skip "${check}" "needs root, run with sudo for this check"
        return 0
    fi
    if ! pc_has dnf; then
        pc_result block "${check}" "dnf not found"
        return 1
    fi
    pkgs="${PC_REQUIRES}"
    [ "${SYS_COPR_ENABLED}" = "yes" ] && pkgs="${pkgs} podshift"
    # shellcheck disable=SC2086
    out="$(LC_ALL=C pc_run 300 dnf install --assumeno ${pkgs} 2>&1)"
    rc=$?
    problems="$(printf '%s\n' "${out}" | grep -E -i 'problem|no match for argument|conflict|failed to resolve|nothing provides|^error' | head -n 15)"
    if [ -n "${problems}" ]; then
        pc_result block "${check}" "dnf cannot resolve them" "${problems}"
        return 1
    fi
    if printf '%s\n' "${out}" | grep -q -i -E 'transaction summary|nothing to do|operation aborted|is this ok'; then
        pc_result ok "${check}" "all packages can be installed"
        return 0
    fi
    pc_result warn "${check}" "unclear result (exit ${rc})" "$(printf '%s\n' "${out}" | tail -n 5)"
    return 0
}

# @description: Runs the Checking packages section: /usr, root, repositories, Copr, Podman, Bash and the dry run.
# @stdout: the section with its check lines and Verdict, or nothing in JSON mode.
# @exitcode: 0 if there is no blocker, 1 on a blocker.
pc_check_packages() {
    local code bad candidate podman
    pc_section "Checking packages"
    case "${SYS_USR_STATE}" in
        read-only*image*)
            pc_result block "System can install packages" "image-based system, /run/ostree-booted exists" "Fedora CoreOS, Atomic desktops and image-based (bootc) Fedora keep /usr read-only.
PodShift does not target these. See ${PC_DOCS}/design-choices.md#fedora-server"
            pc_section_end
            return 1 ;;
        read-only*)
            pc_result block "System can install packages" "/usr is ${SYS_USR_STATE}"
            pc_section_end
            return 1 ;;
        unknown)
            pc_result warn "System can install packages" "could not tell if /usr is writable" ;;
        *)
            pc_result ok "System can install packages" "/usr is writable" ;;
    esac
    if [ "${SYS_IS_ROOT}" = "yes" ]; then
        pc_result ok "Running as root"
    else
        pc_result skip "Running as root" "no, the install needs sudo; run this check with sudo for the dnf dry run"
    fi
    if pc_has curl; then
        bad=""
        code="$(pc_url_code https://mirrors.fedoraproject.org/)"
        [ "${code:-000}" = "000" ] && bad="mirrors.fedoraproject.org"
        code="$(pc_url_code https://download.copr.fedorainfracloud.org/)"
        [ "${code:-000}" = "000" ] && bad="${bad:+${bad}, }download.copr.fedorainfracloud.org"
        if [ -n "${bad}" ]; then
            pc_result warn "Repositories can be reached" "no answer from ${bad}" "dnf needs these to install PodShift. Check the network, DNS or proxy settings."
        else
            pc_result ok "Repositories can be reached" "Fedora mirrors and Copr"
        fi
    else
        pc_result skip "Repositories can be reached" "curl not found"
    fi
    if [ "${SYS_COPR_ENABLED}" = "yes" ]; then
        pc_result ok "PodShift Copr repo" "enabled"
    elif pc_has dnf && dnf copr --help >/dev/null 2>&1; then
        pc_result ok "PodShift Copr repo" "not enabled yet, the install command enables it"
    else
        pc_result warn "PodShift Copr repo" "the dnf copr command is missing" "The install command runs: sudo dnf copr enable -y ${PC_COPR}
On Fedora with dnf5 the copr command comes in the dnf5-plugins package."
    fi
    # Podman 6 or newer.
    podman="Podman ${PC_MIN_PODMAN} or newer"
    if [ -n "${SYS_PODMAN_VERSION}" ] && pc_ver_ge "${SYS_PODMAN_VERSION}" "${PC_MIN_PODMAN}"; then
        pc_result ok "${podman}" "installed ${SYS_PODMAN_VERSION}"
    elif ! pc_has dnf; then
        pc_result warn "${podman}" "cannot check, dnf not found"
    else
        candidate="$(pc_dnf_newest podman)"
        if [ -z "${candidate}" ]; then
            pc_result warn "${podman}" "cannot check, dnf gave no Podman version" "dnf could not read the repositories. Check the network, or run with sudo."
        elif pc_ver_ge "${candidate}" "${PC_MIN_PODMAN}"; then
            pc_result ok "${podman}" "dnf offers ${candidate}${SYS_PODMAN_VERSION:+, installed ${SYS_PODMAN_VERSION}}"
        else
            pc_result block "${podman}" "newest dnf offers is ${candidate}" "PodShift needs Podman ${PC_MIN_PODMAN} or newer."
            pc_section_end
            return 1
        fi
    fi
    # Bash for PodShift's own scripts.
    if [ -z "${SYS_SYSTEM_BASH_VERSION}" ]; then
        pc_result warn "Bash ${PC_MIN_BASH} or newer for PodShift" "could not read the version of ${SYS_SYSTEM_BASH:-bash}"
    elif pc_ver_ge "${SYS_SYSTEM_BASH_VERSION}" "${PC_MIN_BASH}"; then
        pc_result ok "Bash ${PC_MIN_BASH} or newer for PodShift" "${SYS_SYSTEM_BASH_VERSION}"
    else
        pc_result block "Bash ${PC_MIN_BASH} or newer for PodShift" "found ${SYS_SYSTEM_BASH_VERSION}" "PodShift's scripts need Bash ${PC_MIN_BASH} or newer (${SYS_SYSTEM_BASH})."
        pc_section_end
        return 1
    fi
    # A dry run blocker marks the section blocked, so pc_section_end returns 1 for it.
    pc_check_dry_run
    pc_section_end
}

# @description: Prints the TCP ports from PC_PORTS that something already listens on.
# @stdout: the ports in use, space separated, or nothing.
# @exitcode: 1 if ss is missing, 0 otherwise.
pc_ports_in_use() {
    local port listening used
    pc_has ss || return 1
    listening="$(ss -tln 2>/dev/null | awk 'NR > 1 { n = split($4, a, ":"); print a[n] }' | sort -u)"
    used=""
    for port in ${PC_PORTS}; do
        if printf '%s\n' "${listening}" | grep -qx "${port}"; then
            used="${used:+${used} }${port}"
        fi
    done
    printf '%s' "${used}"
}


# Keep in sync with automatic-updates-status in src/server/opt/podshift/fn/utils/automatic-updates-status.sh
# @description: Prints the automatic updates state: missing, timer-off, security, all or download.
# @stdout: one state word.
# @exitcode: 0 always.
pc_automatic_updates_status() {
    local conf default_conf apply_updates upgrade_type file got
    if ! pc_has rpm || ! rpm -q --whatprovides dnf-automatic >/dev/null 2>&1; then
        printf 'missing\n'
        return 0
    fi
    if ! pc_has systemctl || ! systemctl is-enabled --quiet dnf5-automatic.timer 2>/dev/null; then
        printf 'timer-off\n'
        return 0
    fi
    conf="$(pc_path /etc/dnf/automatic.conf)"
    default_conf="$(pc_path /usr/share/dnf5/dnf5-plugins/automatic.conf)"
    apply_updates=""
    upgrade_type=""
    for file in "${conf}" "${default_conf}"; do
        if [ -f "${file}" ]; then
            if [ -z "${apply_updates}" ]; then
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
            if [ -z "${upgrade_type}" ]; then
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
        [ -n "${apply_updates}" ] && [ -n "${upgrade_type}" ] && break
    done
    apply_updates="$(printf '%s' "${apply_updates}" | tr 'A-Z' 'a-z')"
    upgrade_type="$(printf '%s' "${upgrade_type}" | tr 'A-Z' 'a-z')"
    [ -n "${apply_updates}" ] || apply_updates="no"
    [ -n "${upgrade_type}" ] || upgrade_type="default"
    if [ "${apply_updates}" != "yes" ]; then
        printf 'download\n'
        return 0
    fi
    if [ "${upgrade_type}" = "security" ]; then
        printf 'security\n'
        return 0
    fi
    printf 'all\n'
    return 0
}

# @description: Runs the Checking security and clashes section: SELinux, Docker, ports, users, UID and SSH key.
# @stdout: the section with its check lines and Verdict, or nothing in JSON mode.
# @exitcode: 0 always, since this section only gives warnings.
pc_check_clashes() {
    local docker ports users n name home user who why state note
    pc_section "Checking security and clashes"
    why="PodShift relies on SELinux to keep containers apart from the server and from each other.
Fedora has it enforcing by default."
    case "${SYS_SELINUX}" in
        enforcing) pc_result ok "SELinux is enforcing" ;;
        permissive)
            if [ "${SYS_INSTALL_TYPE}" = "desktop" ]; then
                pc_result warn "SELinux is not enforcing" "permissive" "${why}
After installing, run sudo podshift selinux enforce to switch it on."
            else
                pc_result warn "SELinux is not enforcing" "permissive" "${why}
The PodShift install switches it to enforcing."
            fi
            ;;
        *)
            pc_result warn "SELinux is not enforcing" "${SYS_SELINUX}" "${why}
After installing, sudo podshift selinux enforce prints the steps to turn it back on."
            ;;
    esac
    docker=""
    if pc_has rpm; then
        for name in docker-ce moby-engine; do
            rpm -q "${name}" >/dev/null 2>&1 && docker="${docker:+${docker}, }${name} installed"
        done
    fi
    if pc_has systemctl && systemctl is-active --quiet docker 2>/dev/null; then
        docker="${docker:+${docker}, }docker service running"
    fi
    if [ -n "${docker}" ]; then
        pc_result warn "No Docker" "${docker}" "Docker and PodShift's Podman can fight over ports and firewall rules. A machine for PodShift alone is recommended."
    else
        pc_result ok "No Docker"
    fi
    if ports="$(pc_ports_in_use)"; then
        if [ -n "${ports}" ]; then
            pc_result warn "PodShift's ports are free" "in use: ${ports}" "PodShift uses 80 (HTTP), 81 (proxy), 443 (HTTPS) and 1022 (SSH). Something already listens on ${ports}."
        else
            pc_result ok "PodShift's ports are free" "${PC_PORTS}"
        fi
    else
        pc_result skip "PodShift's ports are free" "ss not found"
    fi
    users="$(awk -F: '$3 >= 1000 && $3 < 60000 && $7 !~ /(nologin|false)$/ { print $1 }' "$(pc_path /etc/passwd)" 2>/dev/null | tr '\n' ' ')"
    n=0
    for name in ${users}; do n=$((n + 1)); done
    if [ "${n}" -gt 1 ]; then
        pc_result warn "One person uses this machine" "${n} login users: ${users% }" "Several people log in here, so it looks like a shared machine. A dedicated server or VM is recommended."
    elif [ "${n}" -eq 1 ]; then
        pc_result ok "One person uses this machine" "1 login user: ${users% }"
    else
        pc_result ok "One person uses this machine" "0 login users"
    fi
    who="$(awk -F: -v id="${PC_USER_UID}" '$3 == id && $1 != "podshift" { print $1 }' "$(pc_path /etc/passwd)" 2>/dev/null | head -n 1)"
    if [ -n "${who}" ]; then
        pc_result warn "UID ${PC_USER_UID} is free for the podshift user" "used by ${who}" "PodShift creates its podshift user with UID and GID ${PC_USER_UID}."
    else
        pc_result ok "UID ${PC_USER_UID} is free for the podshift user"
    fi
    # Server installs set SSH to key-only login (50-podshift-auth.conf).
    if [ "${SYS_INSTALL_TYPE}" = "server" ]; then
        user="${SUDO_USER:-${SYS_USER}}"
        home="$(awk -F: -v u="${user}" '$1 == u { print $6 }' "$(pc_path /etc/passwd)" 2>/dev/null)"
        if [ -z "${home}" ]; then
            pc_result skip "SSH key for ${user:-this user}" "home folder not found"
        elif [ -s "$(pc_path "${home}/.ssh/authorized_keys")" ]; then
            pc_result ok "SSH key for ${user}" "${home}/.ssh/authorized_keys"
        elif [ -n "${PC_ROOT}" ] || [ "${SYS_IS_ROOT}" = "yes" ] || [ "${user}" = "${SYS_USER}" ]; then
            pc_result warn "SSH key for ${user}" "no ${home}/.ssh/authorized_keys" "A server install sets SSH to key-only login. Add your SSH key before you install,
or password logins over SSH stop working."
        fi
    fi
    if [ "${SYS_CI_USER_DATA}" = "true" ]; then
        pc_result info "Cloud-init user data" "present" "This server has cloud-init user data, which runs again when the server is rebuilt."
    fi
    # Automatic security updates: never a blocker. Keep in sync with automatic-updates-status.
    state="$(pc_automatic_updates_status)"
    case "${state}" in
        security)
            pc_result ok "Automatic security updates" "security"
            ;;
        all)
            pc_result ok "Automatic security updates" "all updates"
            ;;
        *)
            case "${state}" in
                missing) note="not installed" ;;
                timer-off) note="timer not enabled" ;;
                download) note="download only" ;;
                *) note="${state:-unknown}" ;;
            esac
            if [ "${SYS_INSTALL_TYPE}" = "desktop" ]; then
                pc_result info "Automatic security updates" "${note}" "A desktop install leaves automatic updates as they are."
            else
                pc_result info "Automatic security updates" "${note}" "The server install will switch it on."
            fi
            ;;
    esac
    pc_section_end
}

# ---------- verdict ----------

# @description: Works out the final result code from the recorded checks.
# @stdout: 3 if PodShift is installed, 2 on a blocker, 1 on a warning, 0 otherwise.
# @exitcode: 0 always.
pc_result_code() {
    local i rc
    [ "${PC_INSTALLED}" = "yes" ] && { echo 3; return; }
    rc=0
    i=0
    while [ "${i}" -lt "${PC_N}" ]; do
        case "${PC_R_STATUS[i]}" in
            block) echo 2; return ;;
            warn) rc=1 ;;
        esac
        i=$((i + 1))
    done
    echo "${rc}"
}

# @description: Prints the result name for a result code.
# @arg: $1 - the result code, 0 to 3.
# @stdout: Ready, Ready with warnings, Not possible or Installed.
# @exitcode: 0 always.
pc_result_text() {
    case "$1" in
        0) echo "Ready" ;;
        1) echo "Ready with warnings" ;;
        2) echo "Not possible" ;;
        3) echo "Installed" ;;
    esac
}

# @description: Prints the Summary block with one row per planned section and the final result.
# @arg: $1 - the result code, 0 to 3.
# @stdout: the Summary block, or nothing in JSON mode.
# @exitcode: 0 always.
pc_summary() {
    local rc color text i title found status icon row width line problem msg
    rc="$1"
    case "${rc}" in
        0) color=32; msg="PodShift can be installed here." ;;
        1) color=33; msg="PodShift can be installed here. Read the warnings above first." ;;
        2) color=31; msg="PodShift cannot be installed here. Fix the blocker above and run this check again." ;;
        3) color=36; msg="PodShift is already installed." ;;
    esac
    text="$(pc_result_text "${rc}")"
    pc_say '\n%s %s\n\n' "$(pc_c "1;${color}" "◆")" "$(pc_c 1 "Summary")"
    width=0
    for title in $(printf '%s' "${PC_SECTIONS_PLANNED}" | tr ' |' '_ '); do
        [ "${#title}" -gt "${width}" ] && width=${#title}
    done
    for title in $(printf '%s' "${PC_SECTIONS_PLANNED}" | tr ' |' '_ '); do
        title="${title//_/ }"
        found=""
        i=0
        while [ "${i}" -lt "${PC_S_N}" ]; do
            [ "${PC_S_TITLE[i]}" = "${title}" ] && found="${i}"
            i=$((i + 1))
        done
        problem=""
        if [ -z "${found}" ]; then
            status="skip"; row="not run"
        else
            status="${PC_S_STATUS[found]}"
            problem="${PC_S_PROBLEM[found]}"
            case "${status}" in
                ok) row="passed" ;;
                warn) row="warnings" ;;
                block) row="blocked" ;;
            esac
            if [ "${title}" = "Checking PodShift" ] && [ "${PC_INSTALLED}" = "yes" ]; then
                status="info"; row="installed ${SYS_PODSHIFT_VERSION}"
            fi
        fi
        icon="$(pc_icon "${status}")"
        line="$(printf '    %s %-*s   %s' "${icon}" "${width}" "${title}" "${row}")"
        if [ -n "${problem}" ]; then
            pc_say '%s%*s %s\n' "${line}" $((10 - ${#row})) "" "${problem}"
        else
            pc_say '%s\n' "${line}"
        fi
    done
    pc_say '\n    Result: %s (exit %s)\n' "$(pc_c "1;${color}" "${text}")" "${rc}"
    pc_say '        %s\n' "${msg}"
    if [ "${PC_SKIPPED}" -gt 0 ] && [ "${rc}" != "2" ] && [ "${rc}" != "3" ]; then
        pc_say '        %s check%s skipped. Run with sudo for the full check.\n' "${PC_SKIPPED}" "$([ "${PC_SKIPPED}" -eq 1 ] || echo s)"
    fi
}

# @description: Prints the result, the system facts and every check as JSON.
# @arg: $1 - the result code, 0 to 3.
# @stdout: the JSON document.
# @exitcode: 0 always.
pc_print_json() {
    local rc i sep ud out field key var value
    # Bash 3.2 cannot parse a case inside $( ), so the JSON value is set here.
    case "${SYS_CI_USER_DATA}" in
        true | false) ud="${SYS_CI_USER_DATA}" ;;
        *) ud="null" ;;
    esac
    rc="$1"
    printf '{\n  "tool": "podshift-precheck",\n  "version": %s,\n' "$(pc_json_str "${PC_VERSION}")"
    printf '  "result": %s,\n  "exit_code": %s,\n  "as_root": %s,\n  "skipped": %s,\n' \
        "$(pc_json_str "$(pc_result_text "${rc}")")" "${rc}" \
        "$([ "${SYS_IS_ROOT}" = "yes" ] && echo true || echo false)" "${PC_SKIPPED}"
    printf '  "system": {\n'
    # One "key=VAR" per field: VAR is printed as a JSON string, %VAR as true when it is yes
    # and false otherwise, and +VAR as it is.
    out=""
    for field in \
        os_id=SYS_OS_ID os_name=SYS_OS_NAME os_version=SYS_OS_VERSION os_variant_id=SYS_OS_VARIANT_ID \
        edition=SYS_EDITION edition_name=SYS_EDITION_NAME edition_source=SYS_EDITION_SOURCE \
        install_type=SYS_INSTALL_TYPE kernel=SYS_KERNEL arch=SYS_ARCH bash_running=SYS_BASH_VERSION \
        bash_system=SYS_SYSTEM_BASH_VERSION cpus=SYS_CPU memory=SYS_MEMORY disk_free=SYS_DISK \
        virtualisation=SYS_VIRT hardware_vendor=SYS_HW_VENDOR hardware_product=SYS_HW_PRODUCT \
        cloud_name=SYS_CLOUD_NAME cloud_zone=SYS_CLOUD_ZONE cloud_source=SYS_CLOUD_SOURCE \
        cloud_init_state=SYS_CI_STATE cloud_init_user_data=+ud hostname=SYS_HOSTNAME \
        ip_addresses=SYS_IPS network_backend=SYS_NW_BACKEND network_connection=SYS_NW_CONN \
        network_initializer=SYS_NW_INITIALIZER network_connection_device=SYS_NW_CONN_DEVICE \
        network_default_conn_file=%SYS_NW_CONN_FILE ipv4_method=SYS_NW_METHOD \
        default_route_device=SYS_NW_ROUTE_DEV default_route_gateway=SYS_NW_GATEWAY \
        default_route_family=SYS_NW_ROUTE_FAMILY global_ipv4=SYS_NW_IPV4 selinux=SYS_SELINUX \
        usr=SYS_USR_STATE podshift_version=SYS_PODSHIFT_VERSION podman_version=SYS_PODMAN_VERSION \
        copr_enabled=%SYS_COPR_ENABLED; do
        key="${field%%=*}"
        var="${field#*=}"
        case "${var}" in
            +*) var="${var#+}"; value="${!var}" ;;
            %*) var="${var#%}"; if [ "${!var}" = "yes" ]; then value="true"; else value="false"; fi ;;
            *) value="$(pc_json_str "${!var}")" ;;
        esac
        out="${out:+${out},
}    \"${key}\": ${value}"
    done
    printf '%s\n' "${out}"
    printf '  },\n  "checks": ['
    sep=""
    i=0
    while [ "${i}" -lt "${PC_N}" ]; do
        printf '%s\n    {"section": %s, "status": %s, "name": %s, "note": %s, "detail": %s}' "${sep}" \
            "$(pc_json_str "${PC_R_SECTION[i]}")" "$(pc_json_str "${PC_R_STATUS[i]}")" \
            "$(pc_json_str "${PC_R_NAME[i]}")" "$(pc_json_str "${PC_R_NOTE[i]}")" \
            "$(pc_json_str "${PC_R_DETAIL[i]}")"
        sep=","
        i=$((i + 1))
    done
    printf '\n  ]\n}\n'
}

# ---------- main ----------

# @description: Prints the help text.
# @stdout: the usage, options and exit codes.
# @exitcode: 0 always.
pc_help() {
    cat <<'HELP'
PodShift precheck: can PodShift be installed on this machine?

Usage:
  curl -fsSL https://raw.githubusercontent.com/vellamo-dev/podshift/stable/utils/portable/precheck.sh | bash
  curl -fsSL https://raw.githubusercontent.com/vellamo-dev/podshift/stable/utils/portable/precheck.sh | sudo bash
  bash precheck.sh [--plain] [--json] [--help]

Options:
  --plain   No colours. This is automatic when the output is not a terminal or NO_COLOR is set.
  --json    Print only a JSON result, for scripts.
  --help    Show this help.

Exit codes:
  0 Ready, 1 Ready with warnings, 2 Not possible, 3 Installed, 4 wrong option.

It only reads. It never installs anything, enables a repository or writes a file.
With sudo it also asks dnf for a dry run of PodShift's packages.
HELP
}

# @description: Reads the options, gathers the facts, runs the sections in order and prints the result.
# @arg: $1 - optional options: --plain, --json or --help (-h), in any number.
# @stdout: the report, or the JSON result with --json, or the help text with --help.
# @stderr: a message for an unknown option or a Bash older than 3.2.
# @exitcode: 0 Ready, 1 Ready with warnings, 2 Not possible, 3 Installed, 4 unknown option.
main() {
    local arg plain rc
    pc_init
    plain="no"
    for arg in "$@"; do
        case "${arg}" in
            --plain) plain="yes" ;;
            --json) PC_JSON="yes" ;;
            --help | -h) pc_help; return 0 ;;
            *) echo "precheck: unknown option: ${arg}. See --help." >&2; return 4 ;;
        esac
    done
    if [ "${BASH_VERSINFO[0]}" -lt 3 ] || { [ "${BASH_VERSINFO[0]}" -eq 3 ] && [ "${BASH_VERSINFO[1]}" -lt 2 ]; }; then
        echo "precheck: Bash ${BASH_VERSION} is too old. This check needs Bash ${PC_SELF_MIN_BASH} or newer." >&2
        echo "Result: Not possible (exit 2)" >&2
        return 2
    fi
    if [ "${plain}" = "no" ] && [ -t 1 ] && [ -z "${NO_COLOR+set}" ] && [ -n "${TERM:-}" ] && [ "${TERM:-}" != "dumb" ]; then
        PC_MODE="interactive"
    fi
    pc_has timeout && PC_TIMEOUT="yes"
    pc_gather
    pc_say 'PodShift precheck %s\n' "${PC_VERSION}"
    pc_show_system
    if pc_check_os && pc_check_podshift; then
        pc_check_network && pc_check_packages && pc_check_clashes
    fi
    rc="$(pc_result_code)"
    pc_summary "${rc}"
    [ "${PC_JSON}" = "yes" ] && pc_print_json "${rc}"
    return "${rc}"
}

main "$@"
