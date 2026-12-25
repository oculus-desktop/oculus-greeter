# Built only for `meson test`: the greeter's own sources, apart from the window that needs accounts and a compositor
src = meson.project_source_root() / 'src'

test(
    'greetd',
    executable(
        'test-greetd',
        'GreetdTest.vala',
        'FakeGreetd.vala',
        src / 'GreetdClient.vala',
        src / 'FPrintUtils.vala',
        meson.project_source_root() / 'session-manager' / 'SessionManager.vala',
        dependencies: [ gee_dep, gio_dep, dependency('gio-unix-2.0'), glib_dep, gobject_dep, json_dep ],
        build_by_default: false,
    ),
    timeout: 60,
)

test(
    'widgets',
    executable(
        'test-widgets',
        'WidgetsTest.vala',
        src / 'DesktopIntegration.vala',
        src / 'Cards' / 'BaseCard.vala',
        src / 'Cards' / 'ManualCard.vala',
        src / 'Widgets' / 'ApproverPicker.vala',
        src / 'Widgets' / 'CapsLockRevealer.vala',
        src / 'Widgets' / 'DateTimeWidget.vala',
        src / 'Widgets' / 'EncryptOfferView.vala',
        src / 'Widgets' / 'MigrationView.vala',
        src / 'Widgets' / 'PasswordEntry.vala',
        src / 'Widgets' / 'RecoverySwapView.vala',
        src / 'Widgets' / 'ScreenTime.vala',
        src / 'Widgets' / 'SessionButton.vala',
        config_header,
        dependencies: [ glib_dep, gobject_dep, gio_dep, gtk_dep, granite_dep, json_dep ],
        build_by_default: false,
    ),
    env: ['GSETTINGS_BACKEND=memory'],
    timeout: 90,
)

# The whole greeter, in a window: PAM is a stand-in, and so is everything it asks over D-Bus or greetd's socket
window_conf = configuration_data()
window_conf.merge_from(conf_data)
window_conf.set('CONF_DIR', meson.current_source_dir() / 'conf')

window_sources = files(
    'WindowTest.vala',
    'FakeGreetd.vala',
    'fake-pam.c',
)
foreach name : [
    'Application.vala', 'DesktopIntegration.vala', 'FPrintUtils.vala', 'AfterimageProxy.vala', 'GreetdClient.vala',
    'LockClient.vala', 'pam-helper.vapi', 'MainWindow.vala', 'PantheonAccountsServicePlugin.vala', 'Settings.vala',
    'SettingsPortal.vala', 'Cards/BaseCard.vala', 'Cards/ManualCard.vala', 'Cards/UserCard.vala',
    'Widgets/ApproverPicker.vala', 'Widgets/CapsLockRevealer.vala', 'Widgets/DateTimeWidget.vala',
    'Widgets/EncryptOfferView.vala', 'Widgets/MigrationView.vala', 'Widgets/PasswordEntry.vala',
    'Widgets/RecoverySwapView.vala', 'Widgets/ScreenTime.vala', 'Widgets/SessionButton.vala',
]
    window_sources += files(src / name)
endforeach

test_window = executable(
    'test-window',
    window_sources,
    greeter_resources,
    configure_file(input: meson.project_source_root() / 'config.vala.in', output: 'config.vala',
                   configuration: window_conf),
    include_directories: include_directories('../src'),
    dependencies: [ accountsservice_dep, gobject_dep, glib_dep, gdk_wl_dep, gtk_dep, granite_dep, adw_dep, json_dep,
                    m_dep, pantheon_desktop_shell_dep, wl_client_dep, gee_dep, gio_dep, dependency('gio-unix-2.0') ],
    build_by_default: false,
)
# The greeter's own schema, and the ones it writes a user's settings into
configure_file(input: 'schemas/greeter-test.gschema.xml', output: 'greeter-test.gschema.xml', copy: true)
configure_file(input: meson.project_source_root() / 'data' / 'greeter.gschema.xml', output: 'greeter.gschema.xml',
               copy: true)
window_schemas = custom_target('window-schemas', output: 'gschemas.compiled', build_by_default: false,
                               command: [ find_program('glib-compile-schemas'), '--strict', meson.current_build_dir() ])

foreach mode : [ 'greeter', 'lock', 'no-users' ]
    test(
        'window-' + mode,
        test_window,
        args: [ mode, meson.current_build_dir() ],
        depends: window_schemas,
        env: ['GSETTINGS_BACKEND=memory'],
        timeout: 90,
    )
endforeach
