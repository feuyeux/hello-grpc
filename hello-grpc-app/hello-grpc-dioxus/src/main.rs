mod ui;

use dioxus::desktop::{Config, LogicalSize, WindowBuilder};

fn main() {
    let window = WindowBuilder::new()
        .with_title("Hello gRPC — Dioxus Desktop")
        .with_inner_size(LogicalSize::new(920.0, 680.0))
        .with_min_inner_size(LogicalSize::new(680.0, 500.0));

    dioxus::LaunchBuilder::desktop()
        .with_cfg(Config::new().with_window(window))
        .launch(ui::app);
}
