use std::{
    ffi::{CStr, CString, c_char, c_void},
    path::PathBuf,
    sync::{Mutex, OnceLock},
};

use tauri::{ActivationPolicy, Emitter, Manager};

static APP: OnceLock<tauri::AppHandle> = OnceLock::new();

#[derive(serde::Serialize)]
struct PluginNavigation {
    message: Option<String>,
}

static PLUGIN_NAVIGATION: Mutex<Option<PluginNavigation>> = Mutex::new(None);
static PREFERENCES_SECTION: Mutex<Option<String>> = Mutex::new(None);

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

extern "C" fn update_app_options(payload: *const c_char) {
    if let Some(app) = APP.get() {
        let data = unsafe { CStr::from_ptr(payload) }.to_bytes();
        if let Ok(options) = serde_json::from_slice::<serde_json::Value>(data) {
            let _ = app.emit("app-options-changed", options);
        }
    }
}

extern "C" fn show_preferences() {
    if let Some(window) = APP.get().and_then(|app| app.get_webview_window("main")) {
        if let Ok(native) = window.ns_window() {
            unsafe { kap2_present_dock_window(native) };
        } else {
            let _ = window.show();
            let _ = window.set_focus();
        }
        let _ = window.emit("preferences-shown", ());
    }
}

extern "C" fn update_preferences_section(value: *const c_char) {
    let section = unsafe { CStr::from_ptr(value) }
        .to_string_lossy()
        .into_owned();
    if let Ok(mut current) = PREFERENCES_SECTION.lock() {
        *current = Some(section.clone());
    }
    if let Some(app) = APP.get() {
        let _ = app.emit("preferences-section-changed", &section);
    }
}

extern "C" fn show_plugin_preferences(message: *const c_char) {
    if let Ok(mut navigation) = PLUGIN_NAVIGATION.lock() {
        let message = (!message.is_null()).then(|| {
            unsafe { CStr::from_ptr(message) }
                .to_string_lossy()
                .into_owned()
        });
        *navigation = Some(PluginNavigation { message });
    }
    if let Some(window) = APP.get().and_then(|app| app.get_webview_window("main"))
        && let Ok(native) = window.ns_window()
    {
        unsafe { kap2_select_plugin_preferences_section(native) };
    }
    show_preferences();
    if let Some(app) = APP.get() {
        let _ = app.emit("open-plugin-preferences", ());
    }
}

extern "C" fn plugin_catalog_changed() {
    if let Some(app) = APP.get() {
        let _ = app.emit("plugins-changed", ());
    }
}

type PluginResult = Result<serde_json::Value, String>;

#[derive(serde::Deserialize)]
#[serde(untagged)]
enum PluginReply {
    Value { value: serde_json::Value },
    Error { error: String },
}

extern "C" fn complete_plugin_preference(context: *mut c_void, payload: *const c_char) {
    // Each Swift request calls this once and keeps its JSON string alive for this call.
    let sender =
        unsafe { Box::from_raw(context.cast::<tauri::async_runtime::Sender<PluginResult>>()) };
    let data = unsafe { CStr::from_ptr(payload) }.to_bytes();
    let result = match serde_json::from_slice::<PluginReply>(data) {
        Ok(PluginReply::Value { value }) => Ok(value),
        Ok(PluginReply::Error { error }) => Err(error),
        Err(_) => Err("Could not read the plugin response.".into()),
    };
    let _ = sender.try_send(result);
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
    fn kap2_run_command_line();
    fn kap2_initialize_recorder_menu(show_preferences: extern "C" fn());
    fn kap2_configure_preferences_titlebar(
        window: *mut c_void,
        on_section_change: extern "C" fn(*const c_char),
    );
    fn kap2_select_plugin_preferences_section(window: *mut c_void);
    fn kap2_resize_preferences(height: f64);
    fn kap2_reopen(has_visible_windows: bool);
    fn kap2_present_dock_window(window: *mut c_void);
    fn kap2_restore_menu_bar_mode_if_idle();
    fn kap2_set_quit_callback(callback: extern "C" fn());
    fn kap2_audio_preferences() -> i32;
    fn kap2_set_audio_source(source: i32, enabled: bool);
    fn kap2_set_audio_preferences_callback(callback: extern "C" fn(i32));
    fn kap2_set_app_options_callback(callback: extern "C" fn(*const c_char));
    fn kap2_publish_app_options();
    fn kap2_update_app_option(payload: *const c_char);
    fn kap2_choose_export_folder();
    fn kap2_reveal_export_folder();
    fn kap2_open_login_items_settings();
    fn kap2_connect_plugin_preferences(
        open: extern "C" fn(*const c_char),
        changed: extern "C" fn(),
    );
    fn kap2_plugin_preference(
        request: *const c_char,
        context: *mut c_void,
        reply: extern "C" fn(*mut c_void, *const c_char),
    );
    fn kap2_show_export_history();
    fn kap2_appearance() -> i32;
    fn kap2_set_appearance(value: i32);
    fn kap2_set_appearance_callback(callback: extern "C" fn(i32));
    fn kap2_choose_video();
    fn kap2_show_history();
    fn kap2_import_recordings(encoded: *const std::ffi::c_char);
    fn kap2_accept_plugin_link(url: *const std::ffi::c_char);
    fn kap2_initialize_recovery();
    fn kap2_start_agent_control();
    fn kap2_show_recovery();
    fn kap2_can_quit() -> bool;
}

#[tauri::command]
fn audio_preferences() -> i32 {
    unsafe { kap2_audio_preferences() }
}

#[tauri::command]
fn set_audio_preferences(app: tauri::AppHandle, source: i32, enabled: bool) -> Result<(), String> {
    if source != 1 && source != 2 {
        return Err("Unsupported audio source".into());
    }
    app.run_on_main_thread(move || unsafe { kap2_set_audio_source(source, enabled) })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn resize_preferences(window: tauri::WebviewWindow, height: u32) -> Result<(), String> {
    if window.label() != "main" || height == 0 {
        return Err("Invalid preferences resize request".into());
    }
    window
        .run_on_main_thread(move || unsafe { kap2_resize_preferences(f64::from(height)) })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn preferences_sidebar_section() -> Option<String> {
    PREFERENCES_SECTION.lock().ok()?.clone()
}

#[tauri::command]
fn request_app_options(app: tauri::AppHandle) -> Result<(), String> {
    app.run_on_main_thread(|| unsafe { kap2_publish_app_options() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn update_app_option(app: tauri::AppHandle, payload: serde_json::Value) -> Result<(), String> {
    let encoded = CString::new(payload.to_string()).map_err(|error| error.to_string())?;
    app.run_on_main_thread(move || unsafe { kap2_update_app_option(encoded.as_ptr()) })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn app_options_action(app: tauri::AppHandle, action: &str) -> Result<(), String> {
    let call: unsafe extern "C" fn() = match action {
        "chooseFolder" => kap2_choose_export_folder,
        "revealFolder" => kap2_reveal_export_folder,
        "loginItems" => kap2_open_login_items_settings,
        "exports" => kap2_show_export_history,
        _ => return Err("Unsupported preferences action".into()),
    };
    app.run_on_main_thread(move || unsafe { call() })
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn take_plugin_navigation() -> Option<PluginNavigation> {
    PLUGIN_NAVIGATION.lock().ok()?.take()
}

#[tauri::command]
async fn plugin_preference(app: tauri::AppHandle, request: serde_json::Value) -> PluginResult {
    let request = CString::new(request.to_string()).map_err(|error| error.to_string())?;
    let (sender, mut receiver) = tauri::async_runtime::channel(1);
    app.run_on_main_thread(move || {
        let context = Box::into_raw(Box::new(sender)).cast();
        unsafe { kap2_plugin_preference(request.as_ptr(), context, complete_plugin_preference) };
    })
    .map_err(|error| error.to_string())?;
    receiver
        .recv()
        .await
        .unwrap_or_else(|| Err("The plugin request ended unexpectedly.".into()))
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
    if std::env::args_os().nth(1).is_some() {
        unsafe { kap2_run_command_line() };
        return;
    }

    let app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            audio_preferences,
            set_audio_preferences,
            resize_preferences,
            preferences_sidebar_section,
            request_app_options,
            update_app_option,
            app_options_action,
            take_plugin_navigation,
            plugin_preference,
            appearance_preference,
            set_appearance,
            choose_video,
            show_history,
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
                if window.hide().is_ok() {
                    let _ = window.run_on_main_thread(|| unsafe {
                        kap2_restore_menu_bar_mode_if_idle();
                    });
                }
            }
        })
        .setup(|app| {
            app.set_activation_policy(ActivationPolicy::Accessory);
            let _ = APP.set(app.handle().clone());
            if let Some(window) = app.get_webview_window("main")
                && let Ok(native) = window.ns_window()
            {
                unsafe { kap2_configure_preferences_titlebar(native, update_preferences_section) };
            }
            unsafe {
                kap2_set_quit_callback(request_exit);
                kap2_set_appearance_callback(update_appearance);
                kap2_set_audio_preferences_callback(update_audio_preferences);
                kap2_set_app_options_callback(update_app_options);
                kap2_connect_plugin_preferences(show_plugin_preferences, plugin_catalog_changed);
                kap2_set_appearance(kap2_appearance());
                kap2_initialize_recorder_menu(show_preferences);
                kap2_initialize_recovery();
                kap2_start_agent_control();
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
            has_visible_windows,
            ..
        } => {
            unsafe { kap2_reopen(has_visible_windows) };
        }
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
