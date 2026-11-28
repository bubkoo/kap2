use std::{
    ffi::CString,
    sync::{
        OnceLock,
        atomic::{AtomicI32, Ordering},
    },
};

use tauri::{
    ActivationPolicy, Emitter, Manager,
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
};

struct RecordingMenu {
    select: MenuItem<tauri::Wry>,
    pause: MenuItem<tauri::Wry>,
    stop: MenuItem<tauri::Wry>,
}

static APP: OnceLock<tauri::AppHandle> = OnceLock::new();
static STATUS: AtomicI32 = AtomicI32::new(0);

fn status_name(status: i32) -> &'static str {
    match status {
        1 => "selecting",
        2 => "starting",
        3 => "recording",
        4 => "saving",
        6 => "paused",
        7 => "pausing",
        8 => "resuming",
        9 => "recovery",
        10 => "stopping",
        11 => "stop-delayed",
        12 => "save-delayed",
        13 => "pause-delayed",
        14 => "start-delayed",
        _ => "idle",
    }
}

extern "C" fn update_status(status: i32) {
    if status == 5 {
        if let Some(app) = APP.get() {
            app.exit(0);
        }
        return;
    }
    if STATUS.swap(status, Ordering::Relaxed) == status {
        return;
    }
    let title = match status {
        1 => "Kap2 · Select Area",
        2 => "Kap2 · Starting",
        3 => "● Kap2 · Recording",
        4 => "Kap2 · Saving",
        6 => "Kap2 · Paused",
        7 => "Kap2 · Pausing",
        8 => "Kap2 · Resuming",
        9 => "Kap2 · Recovery Available",
        10 => "Kap2 · Stopping",
        11 => "Kap2 · Stop Delayed",
        12 => "Kap2 · Save Delayed",
        13 => "Kap2 · Pause Delayed",
        14 => "Kap2 · Start Delayed",
        _ => "Kap2",
    };
    if let Some(app) = APP.get() {
        if let Some(tray) = app.tray_by_id("recorder") {
            let _ = tray.set_title(Some(title));
        }
        if let Some(menu) = app.try_state::<RecordingMenu>() {
            let _ = menu.select.set_enabled(matches!(status, 0 | 9));
            let _ = menu.pause.set_text(if matches!(status, 6 | 8) {
                "Resume Recording"
            } else {
                "Pause Recording"
            });
            let _ = menu.pause.set_enabled(matches!(status, 3 | 6));
            let _ = menu.stop.set_text(if status == 1 {
                "Cancel Selection"
            } else if matches!(status, 4 | 10..=12) {
                "View Recovery…"
            } else {
                "Stop Recording"
            });
            let _ = menu
                .stop
                .set_enabled(matches!(status, 1..=4 | 6..=8 | 10..=14));
        }
        let _ = app.emit("recording-status", status_name(status));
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
    fn kap2_show_history();
    fn kap2_import_recordings(encoded: *const std::ffi::c_char);
    fn kap2_initialize_recovery();
    fn kap2_show_recovery();
    fn kap2_can_quit() -> bool;
}

#[tauri::command]
fn recording_status() -> &'static str {
    status_name(STATUS.load(Ordering::Relaxed))
}

#[tauri::command]
fn toggle_pause(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_toggle_recording_pause() })
        .map_err(|error| error.to_string())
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
fn show_history(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_show_history() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn show_recovery(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_show_recovery() })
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
            recording_status,
            toggle_pause,
            audio_preferences,
            set_audio_preferences,
            choose_region,
            stop_recording,
            show_history,
            show_recovery,
            open_recordings
        ])
        .on_webview_event(|webview, event| {
            if let tauri::WebviewEvent::DragDrop(tauri::DragDropEvent::Drop { paths, .. }) = event {
                let paths: Vec<_> = paths.iter().map(|path| path.to_string_lossy()).collect();
                if let Ok(encoded) = serde_json::to_string(&paths) {
                    // JSON escapes NUL, so the C string owns the entire payload during the call.
                    let encoded = CString::new(encoded).expect("JSON contains no NUL");
                    let _ = webview.app_handle().run_on_main_thread(move || unsafe {
                        kap2_import_recordings(encoded.as_ptr());
                    });
                }
            }
        })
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
                "Prepare Recording  ⌥⇧R"
            } else {
                "Prepare Recording"
            };
            let select = MenuItem::with_id(app, "select", select_label, true, None::<&str>)?;
            let pause = MenuItem::with_id(app, "pause", "Pause Recording", false, None::<&str>)?;
            let stop = MenuItem::with_id(app, "stop", "Stop Recording", false, None::<&str>)?;
            let history =
                MenuItem::with_id(app, "history", "Recording History", true, None::<&str>)?;
            let files =
                MenuItem::with_id(app, "files", "Open Recordings Folder", true, None::<&str>)?;
            let recovery =
                MenuItem::with_id(app, "recovery", "Recording Recovery", true, None::<&str>)?;
            let panel = MenuItem::with_id(app, "panel", "Open Kap2", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Quit Kap2", true, None::<&str>)?;
            let menu = Menu::with_items(
                app,
                &[
                    &select, &pause, &stop, &history, &recovery, &files, &panel, &quit,
                ],
            )?;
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
                                "history" => kap2_show_history(),
                                "recovery" => kap2_show_recovery(),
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
            unsafe {
                kap2_set_status_callback(update_status);
                kap2_initialize_recovery();
            }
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
