use std::sync::OnceLock;

use tauri::{
    ActivationPolicy, Manager,
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
};

struct RecordingMenu {
    select: MenuItem<tauri::Wry>,
    pause: MenuItem<tauri::Wry>,
    stop: MenuItem<tauri::Wry>,
}

static APP: OnceLock<tauri::AppHandle> = OnceLock::new();

extern "C" fn update_status(status: i32) {
    if status == 5 {
        if let Some(app) = APP.get() {
            app.exit(0);
        }
        return;
    }
    let title = match status {
        1 => "Kap2 · 框选",
        2 => "Kap2 · 启动中",
        3 => "● Kap2 · 录制中",
        4 => "Kap2 · 保存中",
        6 => "Kap2 · 已暂停",
        7 => "Kap2 · 暂停中",
        8 => "Kap2 · 继续中",
        _ => "Kap2",
    };
    if let Some(app) = APP.get() {
        if let Some(tray) = app.tray_by_id("recorder") {
            let _ = tray.set_title(Some(title));
        }
        if let Some(menu) = app.try_state::<RecordingMenu>() {
            let _ = menu.select.set_enabled(status == 0);
            let _ = menu.pause.set_text(if matches!(status, 6 | 8) {
                "继续录制"
            } else {
                "暂停录制"
            });
            let _ = menu.pause.set_enabled(matches!(status, 3 | 6));
            let _ = menu.stop.set_text(if status == 1 {
                "取消框选"
            } else {
                "停止录制"
            });
            let _ = menu.stop.set_enabled(matches!(status, 1..=3 | 6..=8));
        }
    }
}

unsafe extern "C" {
    fn kap2_set_status_callback(callback: extern "C" fn(i32));
    fn kap2_audio_preferences() -> i32;
    fn kap2_set_audio_preferences(sources: i32);
    fn kap2_choose_region();
    fn kap2_register_recording_shortcut() -> bool;
    fn kap2_stop_recording();
    fn kap2_toggle_recording_pause();
    fn kap2_open_recordings();
    fn kap2_can_quit() -> bool;
}

#[tauri::command]
fn audio_preferences() -> i32 {
    // UserDefaults supports concurrent reads and writes.
    unsafe { kap2_audio_preferences() }
}

#[tauri::command]
fn set_audio_preferences(system: bool, microphone: bool) -> i32 {
    let sources = i32::from(system) | (i32::from(microphone) << 1);
    unsafe { kap2_set_audio_preferences(sources) };
    sources
}

#[tauri::command]
fn choose_region(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_choose_region() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn stop_recording(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_stop_recording() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn open_recordings(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_open_recordings() })
        .map_err(|error| error.to_string())
}

pub fn run() {
    let app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            audio_preferences,
            set_audio_preferences,
            choose_region,
            stop_recording,
            open_recordings
        ])
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                let _ = window.hide();
            }
        })
        .setup(|app| {
            app.set_activation_policy(ActivationPolicy::Accessory);
            // Register a native global hotkey before displaying its hint.
            let select_label = if unsafe { kap2_register_recording_shortcut() } {
                "准备录制  ⌥⇧R"
            } else {
                "准备录制"
            };
            let select = MenuItem::with_id(app, "select", select_label, true, None::<&str>)?;
            let pause = MenuItem::with_id(app, "pause", "暂停录制", false, None::<&str>)?;
            let stop = MenuItem::with_id(app, "stop", "停止录制", false, None::<&str>)?;
            let files = MenuItem::with_id(app, "files", "打开录制文件夹", true, None::<&str>)?;
            let panel = MenuItem::with_id(app, "panel", "打开 Kap2", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "退出 Kap2", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&select, &pause, &stop, &files, &panel, &quit])?;
            TrayIconBuilder::with_id("recorder")
                .title("Kap2")
                .menu(&menu)
                .on_menu_event(|app, event| {
                    let action = event.id().as_ref().to_owned();
                    let handle = app.clone();
                    let _ = app.run_on_main_thread(move || {
                        // The Swift entry points access AppKit and the main-actor recorder.
                        unsafe {
                            match action.as_str() {
                                "select" => kap2_choose_region(),
                                "stop" => kap2_stop_recording(),
                                "pause" => kap2_toggle_recording_pause(),
                                "files" => kap2_open_recordings(),
                                "panel" => {
                                    if let Some(window) = handle.get_webview_window("main") {
                                        let _ = window.show();
                                        let _ = window.set_focus();
                                    }
                                }
                                "quit" => handle.exit(0),
                                _ => {}
                            }
                        }
                    });
                })
                .build(app)?;
            app.manage(RecordingMenu {
                select,
                pause,
                stop,
            });
            let _ = APP.set(app.handle().clone());
            // Setup runs on the main thread before the recorder can receive menu events.
            unsafe { kap2_set_status_callback(update_status) };
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("failed to build Kap2");

    app.run(|_, event| {
        if let tauri::RunEvent::ExitRequested { api, .. } = event {
            // Tauri delivers run events on the main thread.
            if !unsafe { kap2_can_quit() } {
                api.prevent_exit();
            }
        }
    });
}
