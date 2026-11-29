Name:           hdiff
Version:        %{hdiff_version}
Release:        1%{?dist}
Summary:        Desktop diff and merge for text, images, folders, and Git changes
License:        GPL-3.0-only
URL:            https://github.com/MohamedElashri/hdiff
Requires:       gtk4 >= 4.14
Requires:       curl
Requires:       python3
Recommends:     poppler-glib
Recommends:     libheif
Recommends:     lcms2

%description
Compare text, images, folders, and Git changes, and resolve three-way merges.

%install
mkdir -p "%{buildroot}"
cp -a "%{hdiff_stage}/usr" "%{buildroot}/"

%files
%{_bindir}/hdiff
%{_bindir}/hdelta
%dir /usr/lib/hdiff
%license /usr/lib/hdiff/LICENCE.md
/usr/lib/hdiff/assets/
/usr/lib/hdiff/target/
/usr/lib/hdiff/linux/
/usr/lib/hdiff/hdiff
/usr/lib/hdiff/hdelta
%{_datadir}/applications/dev.hdiff.shared-ui.desktop
%{_datadir}/icons/hicolor/scalable/apps/dev.hdiff.shared-ui.svg
