Name: podshift
Version: 0.27.0
Release: 1%{?dist}
Group: PodShift
Summary: Lightweight CD Orchestration
License: AGPL-3.0-or-later
URL: https://github.com/vellamo-dev/podshift
Requires: podman NetworkManager firewalld openssh-server shadow-utils policycoreutils-python-utils fail2ban dnf5-plugin-automatic jq unzip
Requires: cockpit cockpit-podman cockpit-selinux cockpit-files pcp python3-pcp tree nano less glow
BuildArch: noarch
BuildRequires: systemd-rpm-macros
%global branch stable
Source0: https://github.com/vellamo-dev/podshift/archive/refs/heads/%{branch}.tar.gz
Source1: https://raw.githubusercontent.com/vellamo-dev/podshift/%{branch}/src/server/opt/podshift/rpm/postun.sh

%global debug_package %{nil}

%description
PodShift is a lightweight CD orchestration tool that enables
container orchestration within DevSecOps workflows. It eliminates
the need for Kubernetes expertise by deploying container-based
applications through Quadlets. The tool further simplifies the
configuration of consistent environments for development,
testing, staging, and production.

%prep
%setup -q -c

%build

%install
PATH_CURRENT=$(realpath .)
source "${PATH_CURRENT}/podshift-%{branch}/src/deployment/rpm-install.sh" "%{buildroot}" "${PATH_CURRENT}"
install -D -m 0644 "${PATH_CURRENT}/podshift-%{branch}/LICENSE" "%{buildroot}%{_defaultlicensedir}/%{name}/LICENSE"

%files -f files.list
%defattr(-,root,root,-)
%license %{_defaultlicensedir}/%{name}/LICENSE

%post -p /bin/bash
exec > >(tee >(systemd-cat -t podshift-install)) 2>&1
%tmpfiles_create %{_tmpfilesdir}/podshift-dirs.conf
/opt/podshift/rpm/post.sh "$1" || :
echo -e "\tDuration: ${SECONDS}s"
exec >&- 2>&-
wait

%preun -p /bin/bash
exec > >(tee >(systemd-cat -t podshift-install)) 2>&1
/opt/podshift/rpm/preun.sh "$1" || :
echo -e "\tDuration: ${SECONDS}s"
exec >&- 2>&-
wait

%postun -p /bin/bash -f %{SOURCE1}

%posttrans -p /bin/bash
exec > >(tee >(systemd-cat -t podshift-install)) 2>&1
/opt/podshift/rpm/posttrans.sh "$1" || :
echo -e "\tDuration: ${SECONDS}s"
exec >&- 2>&-
wait


%changelog
* Thu Nov 26 2026 Vellamo Dev <no-email@vellamo.fyi> - 0.27.0
- Security: a server install turns on automatic security updates (dnf5-plugin-automatic, security only, no reboot)
- Health check and precheck report whether automatic security updates are on

* Wed Nov 25 2026 Vellamo Dev <no-email@vellamo.fyi> - 0.26.2
- Documentation: keep 3 entries in the spec %changelog; moved 0.25.3, 0.25.2 and 0.25.1 into changelog.md

* Mon Nov 23 2026 Vellamo Dev <no-email@vellamo.fyi> - 0.26.1
- Quadlet removal: reset the failed state of removed units, so a unit killed on stop no longer shows as failed
- Tests: remove-item checks that reset-failed runs for each removed unit after podman quadlet rm
