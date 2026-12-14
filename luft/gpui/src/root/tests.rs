use super::*;
use gpui::{KeyUpEvent, Keystroke, TestAppContext, VisualTestContext, px, size};
use tuist_credentials::{Credentials, CredentialsStore, Directories};

fn draw(cx: &mut VisualTestContext) {
    cx.run_until_parked();
    for _ in 0..2 {
        cx.update(|window, cx| window.draw(cx).clear(cx));
    }
}

// GPUI's keystroke convenience method emits only key-down. Real buttons activate
// on key-up, so test both halves, including focus changes between them.
fn press(cx: &mut VisualTestContext, key: &'static str) {
    cx.simulate_keystrokes(key);
    cx.simulate_event(KeyUpEvent {
        keystroke: Keystroke::parse(key).unwrap(),
    });
    draw(cx);
}

fn accounts(path: &std::path::Path, signed_in: bool) -> (Accounts, Arc<Session>) {
    let directories = Directories {
        config: path.join("config"),
        state: path.join("state"),
        data: path.join("data"),
    };
    let server = Url::parse("https://luft.work").unwrap();
    let owner = if signed_in {
        server.clone()
    } else {
        Url::parse("https://saved.example.test").unwrap()
    };
    CredentialsStore::new(&directories.config).store(&owner, &Credentials {
            access_token: "e30.eyJzdWIiOiAiYW5hIiwgInByZWZlcnJlZF91c2VybmFtZSI6ICJhbmEiLCAiZXhwIjogNDEwMjQ0NDgwMCwgInR5cGUiOiAiYWNjb3VudCJ9.".into(),
            refresh_token: Some("fixture-only".into()),
            oauth_client_id: None,
            rejected: None,
        }).unwrap();
    let accounts = Accounts::new(directories);
    accounts.remember(&owner).unwrap();
    accounts.remember(&server).unwrap();
    let session = Arc::new(accounts.current_session(server).unwrap());
    (accounts, session)
}

#[gpui::test]
fn signed_out_keyboard_form_and_compact_scrolling(cx: &mut TestAppContext) {
    cx.update(|cx| {
        crate::keyboard::init(cx);
        crate::input::init(cx);
        init(cx);
    });
    let directory = tempfile::tempdir().unwrap();
    let (accounts, session) = accounts(directory.path(), false);
    let status = session.status().map_err(|error| error.to_string());
    let (root, cx) =
        cx.add_window_view(|window, cx| Root::new(session, accounts, status, window, cx));
    cx.update(|window, _| window.activate_window());
    cx.simulate_resize(size(px(640.), px(400.)));
    draw(cx);
    assert!(cx.debug_bounds("account-menu-trigger").is_none());
    cx.dispatch_action(ToggleAccountMenu);
    draw(cx);
    root.read_with(cx, |root, _| assert!(root.menu.is_none()));
    // Four providers followed by account/server entry. No hidden avatar stop.
    for _ in 0..5 {
        press(cx, "tab");
    }
    press(cx, "space");
    root.read_with(cx, |root, _| assert!(root.editing_accounts));
    let viewport = cx.debug_bounds("account-scroll-viewport").unwrap();
    assert!(cx.debug_bounds("server-url-field").unwrap().bottom() > viewport.bottom());
    press(cx, "tab"); // Done -> saved account -> server field.
    press(cx, "tab");
    let field = cx.debug_bounds("server-url-field").unwrap();
    assert!(
        field.top() >= viewport.top() && field.bottom() <= viewport.bottom(),
        "field: {field:?}, viewport: {viewport:?}"
    );
    press(
        cx,
        if cfg!(target_os = "macos") {
            "cmd-a"
        } else {
            "ctrl-a"
        },
    );
    cx.simulate_input("http://invalid.example.test");
    press(cx, "enter");
    assert!(cx.debug_bounds("server-url-error").is_some());
    press(cx, "escape");
    root.read_with(cx, |root, _| assert!(!root.editing_accounts));
    assert!(cx.debug_bounds("account-menu-trigger").is_none());
    // Focus returns to the first provider; reverse traversal reaches the footer
    // and account/server entry, which must still activate with Enter.
    press(cx, "shift-tab");
    press(cx, "shift-tab");
    press(cx, "enter");
    root.read_with(cx, |root, _| assert!(root.editing_accounts));
}

#[gpui::test]
fn account_menu_keyboard_exit_restore_settings_and_sign_out(cx: &mut TestAppContext) {
    cx.update(|cx| {
        crate::keyboard::init(cx);
        crate::input::init(cx);
        init(cx);
    });
    let directory = tempfile::tempdir().unwrap();
    let (accounts, session) = accounts(directory.path(), true);
    let status = session.status().map_err(|error| error.to_string());
    let (root, cx) =
        cx.add_window_view(|window, cx| Root::new(session, accounts, status, window, cx));
    cx.update(|window, _| window.activate_window());
    draw(cx);
    let avatar_bounds = cx.debug_bounds("account-menu-trigger").unwrap();
    press(cx, "tab");
    assert_eq!(
        cx.debug_bounds("account-menu-trigger").unwrap(),
        avatar_bounds
    );
    let opener = cx.update(|window, cx| window.focused(cx).unwrap());
    cx.deactivate_window();
    cx.update(|window, _| window.activate_window());
    // Activation synchronizes shared credentials asynchronously. A covered
    // control must lose focus until that work finishes, then regain it.
    while cx.update(|window, _| opener.is_focused(window)) && cx.executor().tick() {}
    cx.update(|window, _| assert!(!opener.is_focused(window)));
    draw(cx);
    cx.update(|window, _| assert!(opener.is_focused(window)));
    cx.simulate_keystrokes("space");
    cx.simulate_event(KeyUpEvent {
        keystroke: Keystroke::parse("space").unwrap(),
    });
    // A local menu opens immediately, without the global account-operation
    // overlay, even before its background metadata refresh can complete.
    root.read_with(cx, |root, _| {
        assert!(root.menu.is_some());
        assert!(!root.busy);
    });
    draw(cx);
    press(cx, "escape");
    press(cx, "enter");
    root.read_with(cx, |root, _| assert!(root.menu.is_some()));
    press(cx, "tab"); // Close and leave, rather than trap focus on the opener.
    root.read_with(cx, |root, _| assert!(root.menu.is_none()));
    // The workspace switcher precedes Home and the three creation buttons.
    for _ in 0..4 {
        press(cx, "tab");
    }
    press(cx, "enter");
    root.read_with(cx, |root, cx| {
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Dms)
    });
    for _ in 0..2 {
        press(cx, "shift-tab");
    }
    press(cx, "space");
    root.read_with(cx, |root, cx| {
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Threads)
    });
    cx.dispatch_action(ToggleAccountMenu);
    draw(cx);
    press(cx, "end");
    press(cx, "up");
    press(cx, "up");
    press(cx, "up");
    press(cx, "enter");
    let github = root.read_with(cx, |root, _| root.github_window.unwrap());
    let screen = root.read_with(cx, |root, _| root.screen.entity_id());
    let mut connection = VisualTestContext::from_window(github.into(), cx);
    connection.simulate_resize(size(px(360.), px(300.)));
    draw(&mut connection);
    assert!(connection.debug_bounds("github-connection").is_some());
    assert!(connection.debug_bounds("Continue with GitHub").is_some());
    connection.simulate_keystrokes("escape");
    draw(cx);
    root.read_with(cx, |root, _| assert_eq!(root.screen.entity_id(), screen));
    cx.dispatch_action(ToggleAccountMenu);
    draw(cx);
    press(cx, "end");
    for _ in 0..4 {
        press(cx, "up");
    }
    press(cx, "enter");
    root.read_with(cx, |root, _| {
        assert!(root.settings_window.is_some() && root.menu.is_none())
    });
    let handle = root.read_with(cx, |root, _| root.settings_window.unwrap());
    let mut settings = VisualTestContext::from_window(handle.into(), cx);
    draw(&mut settings);
    assert!(settings.debug_bounds("settings-App").is_some());
    settings.simulate_keystrokes("escape");
    draw(cx);
    root.read_with(cx, |root, _| assert!(root.settings_window.is_none()));
    // Settings is a separate window: the workspace keeps its previous focus.
    press(cx, "space");
    root.read_with(cx, |root, cx| {
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Threads)
    });
    cx.dispatch_action(ToggleAccountMenu);
    draw(cx);
    root.read_with(cx, |root, _| assert!(root.menu.is_some()));
    press(cx, "end");
    press(cx, "enter");
    root.read_with(cx, |root, _| {
        assert!(matches!(root.status, Some(Status::SignedOut)))
    });
    // A vanished avatar must not survive as a hidden keyboard stop.
    press(cx, "shift-tab");
    press(cx, "shift-tab");
    press(cx, "enter");
    root.read_with(cx, |root, _| assert!(root.editing_accounts));
}

#[gpui::test]
fn workspace_menu_opens_organization_settings_without_leaving_home(cx: &mut TestAppContext) {
    cx.update(|cx| {
        crate::keyboard::init(cx);
        crate::input::init(cx);
        init(cx);
    });
    let directory = tempfile::tempdir().unwrap();
    let (accounts, session) = accounts(directory.path(), true);
    let status = session.status().map_err(|error| error.to_string());
    let (root, cx) =
        cx.add_window_view(|window, cx| Root::new(session, accounts, status, window, cx));
    cx.update(|window, _| window.activate_window());
    draw(cx);
    let home = cx.debug_bounds("navigation-Home").unwrap();
    for keyboard in [true, false] {
        let switcher = cx.debug_bounds("workspace-switcher").unwrap();
        cx.simulate_click(switcher.center(), gpui::Modifiers::none());
        draw(cx);
        assert_eq!(cx.debug_bounds("navigation-Home").unwrap(), home);
        if keyboard {
            press(cx, "end");
            press(cx, "enter");
        } else {
            let settings = cx.debug_bounds("organization-settings-menu-item").unwrap();
            cx.simulate_click(settings.center(), gpui::Modifiers::none());
            draw(cx);
        }
        assert!(cx.debug_bounds("workspace-menu").is_none());
        let handle = root.read_with(cx, |root, cx| {
            assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Home);
            root.settings_window.unwrap()
        });
        let mut settings = VisualTestContext::from_window(handle.into(), cx);
        draw(&mut settings);
        assert!(settings.debug_bounds("settings-Organizations").is_some());
        settings.simulate_keystrokes("escape");
        draw(cx);
        root.read_with(cx, |root, _| assert!(root.settings_window.is_none()));
    }
}

#[gpui::test]
fn closing_a_preview_returns_focus_to_the_sidebar(cx: &mut TestAppContext) {
    cx.update(|cx| {
        crate::keyboard::init(cx);
        crate::input::init(cx);
        init(cx);
    });
    let directory = tempfile::tempdir().unwrap();
    let (accounts, session) = accounts(directory.path(), true);
    let status = session.status().map_err(|error| error.to_string());
    let (root, cx) =
        cx.add_window_view(|window, cx| Root::new(session, accounts, status, window, cx));
    cx.update(|window, _| window.activate_window());
    cx.update(|window, cx| {
        root.update(cx, |root, cx| {
            root.receive_urls(
                vec!["https://luft.work/team/app/previews/p1".into()],
                window,
                cx,
            )
        })
    });
    draw(cx);
    let back = cx.debug_bounds("close-preview").unwrap();
    assert!(cx.debug_bounds("workspace-heading").is_some());
    cx.simulate_click(back.center(), gpui::Modifiers::none());
    draw(cx);
    assert!(cx.debug_bounds("workspace-heading").is_none());
    root.read_with(cx, |root, cx| {
        assert!(root.navigation.read(cx).preview.is_none())
    });
    // Focus returns to Home; three stops later is the DMs creation button.
    for _ in 0..3 {
        press(cx, "tab");
    }
    press(cx, "enter");
    root.read_with(cx, |root, cx| {
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Dms)
    });
}

#[gpui::test]
fn destination_shortcuts_open_creation_flows_and_close_the_account_menu(cx: &mut TestAppContext) {
    cx.update(|cx| {
        crate::keyboard::init(cx);
        crate::input::init(cx);
        init(cx);
        crate::workspace::init(cx);
    });
    let directory = tempfile::tempdir().unwrap();
    let (accounts, session) = accounts(directory.path(), true);
    let status = session.status().map_err(|error| error.to_string());
    let (root, cx) =
        cx.add_window_view(|window, cx| Root::new(session, accounts, status, window, cx));
    cx.update(|window, _| window.activate_window());
    draw(cx);
    let modifier = if cfg!(target_os = "macos") {
        "cmd"
    } else {
        "ctrl"
    };
    assert!(cx.debug_bounds("shortcut-Home").is_none());
    // Holding the command modifier must not add sidebar labels or change layout.
    let avatar = root.read_with(cx, |root, _| root.avatar_focus.clone());
    cx.update(|window, cx| window.focus(&avatar, cx));
    draw(cx);
    let modifiers = gpui::Modifiers {
        platform: cfg!(target_os = "macos"),
        control: !cfg!(target_os = "macos"),
        ..Default::default()
    };
    cx.simulate_event(gpui::ModifiersChangedEvent {
        modifiers,
        ..Default::default()
    });
    draw(cx);
    assert!(cx.debug_bounds("shortcut-Home").is_none());
    assert!(cx.debug_bounds("shortcut-Ops").is_none());
    cx.simulate_event(gpui::ModifiersChangedEvent::default());
    draw(cx);
    assert!(cx.debug_bounds("shortcut-Home").is_none());
    for (key, tab) in [
        ("3", tuist_navigation::Tab::Lounges),
        ("4", tuist_navigation::Tab::Dms),
        ("5", tuist_navigation::Tab::Dms), // Ops is hidden; its shortcut does nothing.
        ("2", tuist_navigation::Tab::Threads),
        ("1", tuist_navigation::Tab::Home),
    ] {
        cx.simulate_keystrokes(&format!("{modifier}-{key}"));
        draw(cx);
        root.read_with(cx, |root, cx| assert_eq!(root.navigation.read(cx).tab, tab));
    }
    // A shortcut also works from the account menu, which it closes.
    cx.dispatch_action(ToggleAccountMenu);
    draw(cx);
    cx.simulate_keystrokes(&format!("{modifier}-3"));
    draw(cx);
    root.read_with(cx, |root, cx| {
        assert!(root.menu.is_none());
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Lounges)
    });
    // The DMs section's add button opens creation without visiting a list page.
    let add_dm = cx.debug_bounds("navigation-DMs").unwrap();
    cx.simulate_click(add_dm.center(), gpui::Modifiers::none());
    draw(cx);
    root.read_with(cx, |root, cx| {
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Dms)
    });
    // The Threads add button opens the new-thread composer directly.
    let add_thread = cx.debug_bounds("navigation-Threads").unwrap();
    cx.simulate_click(add_thread.center(), gpui::Modifiers::none());
    draw(cx);
    assert!(cx.debug_bounds("new-conversation-page").is_some());
    cx.simulate_input("Keep this sidebar draft");
    press(cx, "shift-tab");
    press(cx, "enter");
    root.read_with(cx, |root, cx| {
        assert_eq!(root.navigation.read(cx).tab, tuist_navigation::Tab::Home)
    });
}

#[gpui::test]
fn command_menu_filters_navigates_opens_settings_and_restores_focus(cx: &mut TestAppContext) {
    cx.update(|cx| {
        crate::keyboard::init(cx);
        crate::input::init(cx);
        init(cx);
    });
    let directory = tempfile::tempdir().unwrap();
    let (accounts, session) = accounts(directory.path(), true);
    let status = session.status().map_err(|error| error.to_string());
    let (root, cx) =
        cx.add_window_view(|window, cx| Root::new(session, accounts, status, window, cx));
    cx.update(|window, _| window.activate_window());
    cx.simulate_resize(size(px(640.), px(400.)));
    draw(cx);
    let shortcut = if cfg!(target_os = "macos") {
        "cmd-k"
    } else {
        "ctrl-k"
    };
    press(cx, shortcut);
    let palette = cx.debug_bounds("command-palette").unwrap();
    assert!(palette.top() >= px(0.) && palette.bottom() <= px(400.));
    cx.simulate_input("NEW LOUNGE");
    draw(cx);
    assert!(cx.debug_bounds("command-0").is_some());
    assert!(cx.debug_bounds("command-1").is_none());
    press(cx, "enter");
    root.read_with(cx, |root, cx| {
        assert!(root.palette.is_none());
        assert_eq!(root.navigation.read(cx).tab, Tab::Lounges);
    });
    let previous = cx.update(|window, cx| window.focused(cx).unwrap());
    press(cx, shortcut);
    cx.simulate_input("no such command");
    draw(cx);
    press(cx, "enter");
    assert!(cx.debug_bounds("command-palette").is_some());
    press(cx, "tab");
    press(cx, "escape");
    cx.update(|window, _| assert!(previous.is_focused(window)));
    press(cx, shortcut);
    cx.simulate_input("settings");
    draw(cx);
    press(cx, "down");
    press(cx, "enter");
    root.read_with(cx, |root, _| {
        assert!(root.palette.is_none());
        assert!(root.settings_window.is_some());
    });
}
