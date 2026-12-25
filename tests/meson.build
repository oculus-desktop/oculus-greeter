# Built only for `meson test`: the greeter's own sources, apart from the window that needs accounts and a compositor
src = meson.project_source_root() / 'src'

test(
    'greetd',
    executable(
        'test-greetd',
        'GreetdTest.vala',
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
