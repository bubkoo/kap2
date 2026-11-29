use std::{ffi::CString, path::PathBuf, sync::OnceLock};

use tauri::{ActivationPolicy, Emitter, Manager};

static APP: OnceLock<tauri::AppHandle> = OnceLock::new();
extern "C" fn request_exit() {
    if let Some(app) = APP.get() {
        app.exit(0);
    }
}

extern "C" fn update_appearance(value: i32) {
    if let Some(app) = APP.get() {
        let _ = app.emit("appearance-changed", Appearance::from(value));
    }
}

extern "C" fn update_audio_preferences(sources: i32) {
    if let Some(app) = APP.get() {
        let _ = app.emit("audio-preferences-changed", sources);
    }
}

extern "C" fn show_preferences() {
    if let Some(window) = APP.get().and_then(|app| app.get_webview_window("main")) {
        let _ = window.show();
        let _ = window.set_focus();
    }
}

#[derive(Clone, Copy, serde::Deserialize, serde::Serialize)]
#[repr(i32)]
#[serde(rename_all = "lowercase")]
enum Appearance {
    System = 0,
    Light = 1,
    Dark = 2,
}

impl From<i32> for Appearance {
    fn from(value: i32) -> Self {
        match value {
            1 => Self::Light,
            2 => Self::Dark,
            _ => Self::System,
        }
    }
}

unsafe extern "C" {
    fn kap2_initialize_recorder_menu(show_preferences: extern "C" fn());
    fn kap2_set_quit_callback(callback: extern "C" fn());
    fn kap2_audio_preferences() -> i32;
    fn kap2_set_audio_preferences(sources: i32);
    fn kap2_set_audio_preferences_callback(callback: extern "C" fn(i32));
    fn kap2_appearance() -> i32;
    fn kap2_set_appearance(value: i32);
    fn kap2_set_appearance_callback(callback: extern "C" fn(i32));
    fn kap2_choose_video();
    fn kap2_show_history();
    fn kap2_show_plugins();
    fn kap2_center_preferences_title(window: *mut std::ffi::c_void);
    fn kap2_import_recordings(encoded: *const std::ffi::c_char);
    fn kap2_accept_plugin_link(url: *const std::ffi::c_char);
    fn kap2_initialize_recovery();
    fn kap2_show_recovery();
    fn kap2_can_quit() -> bool;
}

#[tauri::command]
fn audio_preferences() -> i32 {
    // UserDefaults supports concurrent reads and writes.
    unsafe { kap2_audio_preferences() }
}

#[tauri::command]
fn set_audio_preferences(app: tauri::AppHandle, source: i32, enabled: bool) -> Result<(), String> {
    if source != 1 && source != 2 {
        return Err("Unsupported audio source".into());
    }
    app.run_on_main_thread(move || unsafe {
        let current = kap2_audio_preferences();
        let next = if enabled {
            current | source
        } else {
            current & !source
        };
        kap2_set_audio_preferences(next);
    })
    .map_err(|error| error.to_string())
}

#[tauri::command]
fn appearance_preference() -> Appearance {
    unsafe { kap2_appearance() }.into()
}

#[tauri::command]
fn set_appearance(app: tauri::AppHandle, appearance: Appearance) -> Result<(), String> {
    app.run_on_main_thread(move || unsafe { kap2_set_appearance(appearance as i32) })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn choose_video(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_choose_video() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn show_history(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_show_history() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn show_plugins(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_show_plugins() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn show_recovery(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_show_recovery() })
        .map_err(|error| error.to_string())
}

fn import_paths(app: &tauri::AppHandle, paths: &[PathBuf]) {
    if paths.is_empty() {
        return;
    }
    let paths: Vec<_> = paths.iter().map(|path| path.to_string_lossy()).collect();
    if let Ok(encoded) = serde_json::to_string(&paths) {
        // JSON escapes NUL, so the C string owns the entire payload during the call.
        let encoded = CString::new(encoded).expect("JSON contains no NUL");
        let _ = app.run_on_main_thread(move || unsafe {
            kap2_import_recordings(encoded.as_ptr());
        });
    }
}

pub fn run() {
    let app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            audio_preferences,
            set_audio_preferences,
            appearance_preference,
            set_appearance,
            choose_video,
            show_history,
            show_plugins,
            show_recovery
        ])
        .on_webview_event(|webview, event| {
            if let tauri::WebviewEvent::DragDrop(tauri::DragDropEvent::Drop { paths, .. }) = event {
                import_paths(webview.app_handle(), paths);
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
            let _ = APP.set(app.handle().clone());
            if let Some(window) = app.get_webview_window("main") {
                if let Ok(native) = window.ns_window() {
                    unsafe { kap2_center_preferences_title(native) };
                }
            }
            unsafe {
                kap2_set_quit_callback(request_exit);
                kap2_set_appearance_callback(update_appearance);
                kap2_set_audio_preferences_callback(update_audio_preferences);
                kap2_set_appearance(kap2_appearance());
                kap2_initialize_recorder_menu(show_preferences);
                kap2_initialize_recovery();
            }
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("failed to build Kap2");

    app.run(|app, event| match event {
        tauri::RunEvent::ExitRequested { api, .. } => {
            // Tauri delivers run events on the main thread.
            if !unsafe { kap2_can_quit() } {
                api.prevent_exit();
            }
        }
        tauri::RunEvent::Reopen {
            has_visible_windows: false,
            ..
        } => show_preferences(),
        tauri::RunEvent::Opened { urls, .. } => {
            for url in urls.iter().filter(|url| url.scheme() == "kap2") {
                if let Ok(value) = std::ffi::CString::new(url.as_str()) {
                    unsafe { kap2_accept_plugin_link(value.as_ptr()) }
                }
            }
            let files: Vec<_> = urls
                .into_iter()
                .filter_map(|url| url.to_file_path().ok())
                .collect();
            import_paths(app, &files);
        }
        _ => {}
    });
}
