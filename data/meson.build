gnome = import('gnome')
app_resources = gnome.compile_resources('anthology-resources', 'anthology.gresource.xml', c_name: 'anthology')
i18n = import('i18n')
i18n.merge_file(input: 'com.vysp3r.Anthology.desktop.in', output: 'com.vysp3r.Anthology.desktop',
  type: 'desktop', po_dir: '../po', install: true, install_dir: get_option('datadir') / 'applications')
i18n.merge_file(input: 'com.vysp3r.Anthology.metainfo.xml.in', output: 'com.vysp3r.Anthology.metainfo.xml',
  po_dir: '../po', install: true, install_dir: get_option('datadir') / 'metainfo')
install_data('icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg',
  install_dir: get_option('datadir') / 'icons/hicolor/scalable/apps')
install_data('icons/hicolor/32x32/apps/com.vysp3r.Anthology.png',
  install_dir: get_option('datadir') / 'icons/hicolor/32x32/apps')
install_data('icons/hicolor/symbolic/apps/com.vysp3r.Anthology-symbolic.svg',
  install_dir: get_option('datadir') / 'icons/hicolor/symbolic/apps')
