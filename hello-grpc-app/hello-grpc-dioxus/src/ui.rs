use chrono::Local;
use dioxus::prelude::*;
use hello_grpc_dioxus::grpc_client::{
    format_error, format_talk_response, random_language_batch, random_language_index,
    ConnectionSettings, GrpcClient, RpcKind,
};

const STYLE_CSS: &str = include_str!("styles.css");

#[derive(Debug, Clone, PartialEq, Eq)]
enum LogLevel {
    Info,
    Req,
    Res,
    Err,
}

impl LogLevel {
    fn label(&self) -> &'static str {
        match self {
            LogLevel::Info => "INFO",
            LogLevel::Req => "REQ",
            LogLevel::Res => "RES",
            LogLevel::Err => "ERR",
        }
    }

    fn css_class(&self) -> &'static str {
        match self {
            LogLevel::Info => "log-tag tag-info",
            LogLevel::Req => "log-tag tag-req",
            LogLevel::Res => "log-tag tag-res",
            LogLevel::Err => "log-tag tag-err",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct LogEntry {
    id: usize,
    time: String,
    level: LogLevel,
    message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RunStatus {
    Idle,
    Running,
    Success,
    Error,
}

fn push_log(logs: &mut Signal<Vec<LogEntry>>, next_id: &mut Signal<usize>, level: LogLevel, message: impl Into<String>) {
    let id = *next_id.read();
    next_id.set(id + 1);
    let time = Local::now().format("%H:%M:%S%.3f").to_string();
    logs.write().push(LogEntry {
        id,
        time,
        level,
        message: message.into(),
    });
}

fn parse_settings(
    host: &str,
    port_text: &str,
    timeout_text: &str,
    use_tls: bool,
    tls_domain: &str,
    cert_base_path: &str,
) -> Result<ConnectionSettings, String> {
    let port = port_text
        .trim()
        .parse::<u16>()
        .map_err(|_| format!("Invalid port '{}': must be 1..65535", port_text.trim()))?;
    let timeout_seconds = timeout_text
        .trim()
        .parse::<u64>()
        .map_err(|_| format!("Invalid timeout '{}': must be a positive integer", timeout_text.trim()))?;
    let settings = ConnectionSettings {
        host: host.trim().to_string(),
        port,
        use_tls,
        tls_domain: tls_domain.trim().to_string(),
        cert_base_path: cert_base_path.trim().to_string(),
        timeout_seconds,
    };
    settings.validate().map_err(|e| e.to_string())?;
    Ok(settings)
}

pub fn app() -> Element {
    let defaults = ConnectionSettings::default();

    let mut host = use_signal(|| defaults.host.clone());
    let mut port_text = use_signal(|| defaults.port.to_string());
    let mut timeout_text = use_signal(|| defaults.timeout_seconds.to_string());
    let mut use_tls = use_signal(|| defaults.use_tls);
    let mut tls_domain = use_signal(|| defaults.tls_domain.clone());
    let mut cert_base_path = use_signal(|| defaults.cert_base_path.clone());

    let mut logs = use_signal(Vec::<LogEntry>::new);
    let mut next_log_id = use_signal(|| 1usize);
    let mut status = use_signal(|| RunStatus::Idle);

    let is_running = *status.read() == RunStatus::Running;
    let platform = format!("{} / {}", std::env::consts::OS, std::env::consts::ARCH);

    let endpoint_preview = {
        let scheme = if *use_tls.read() { "https" } else { "http" };
        let h = host.read();
        let p = port_text.read();
        format!(
            "{}://{}:{}",
            scheme,
            if h.trim().is_empty() { "localhost" } else { h.trim() },
            if p.trim().is_empty() { "9996" } else { p.trim() }
        )
    };

    let mut trigger_rpcs = move |kinds: Vec<RpcKind>| {
        if *status.read() == RunStatus::Running {
            return;
        }
        let parsed = parse_settings(
            &host.read(),
            &port_text.read(),
            &timeout_text.read(),
            *use_tls.read(),
            &tls_domain.read(),
            &cert_base_path.read(),
        );
        let settings = match parsed {
            Ok(s) => s,
            Err(msg) => {
                status.set(RunStatus::Error);
                push_log(&mut logs, &mut next_log_id, LogLevel::Err, msg);
                return;
            }
        };

        status.set(RunStatus::Running);
        spawn(async move {
            push_log(
                &mut logs,
                &mut next_log_id,
                LogLevel::Info,
                format!("Connecting to {} ...", settings.endpoint_url()),
            );

            let mut client = match GrpcClient::connect(&settings).await {
                Ok(c) => {
                    push_log(&mut logs, &mut next_log_id, LogLevel::Info, "Connected");
                    c
                }
                Err(err) => {
                    status.set(RunStatus::Error);
                    push_log(&mut logs, &mut next_log_id, LogLevel::Err, format_error(&err));
                    return;
                }
            };

            let mut had_error = false;
            for kind in kinds {
                match kind {
                    RpcKind::Unary => {
                        let data = random_language_index();
                        push_log(
                            &mut logs,
                            &mut next_log_id,
                            LogLevel::Req,
                            format!("[{}] data=\"{}\"", kind.label(), data),
                        );
                        match client.unary_call(data).await {
                            Ok(resp) => push_log(
                                &mut logs,
                                &mut next_log_id,
                                LogLevel::Res,
                                format_talk_response(&resp),
                            ),
                            Err(err) => {
                                had_error = true;
                                push_log(&mut logs, &mut next_log_id, LogLevel::Err, format_error(&err));
                            }
                        }
                    }
                    RpcKind::ServerStreaming => {
                        let batch = random_language_batch();
                        push_log(
                            &mut logs,
                            &mut next_log_id,
                            LogLevel::Req,
                            format!("[{}] data=\"{}\"", kind.label(), batch),
                        );
                        match client.server_streaming_call(batch).await {
                            Ok(resps) => {
                                for (i, resp) in resps.iter().enumerate() {
                                    push_log(
                                        &mut logs,
                                        &mut next_log_id,
                                        LogLevel::Res,
                                        format!("#{} {}", i + 1, format_talk_response(resp)),
                                    );
                                }
                            }
                            Err(err) => {
                                had_error = true;
                                push_log(&mut logs, &mut next_log_id, LogLevel::Err, format_error(&err));
                            }
                        }
                    }
                    RpcKind::ClientStreaming => {
                        let items = vec![
                            random_language_index(),
                            random_language_index(),
                            random_language_index(),
                        ];
                        push_log(
                            &mut logs,
                            &mut next_log_id,
                            LogLevel::Req,
                            format!("[{}] items={:?}", kind.label(), items),
                        );
                        match client.client_streaming_call(items).await {
                            Ok(resp) => push_log(
                                &mut logs,
                                &mut next_log_id,
                                LogLevel::Res,
                                format_talk_response(&resp),
                            ),
                            Err(err) => {
                                had_error = true;
                                push_log(&mut logs, &mut next_log_id, LogLevel::Err, format_error(&err));
                            }
                        }
                    }
                    RpcKind::BidirectionalStreaming => {
                        let items = vec![
                            random_language_index(),
                            random_language_index(),
                            random_language_index(),
                        ];
                        push_log(
                            &mut logs,
                            &mut next_log_id,
                            LogLevel::Req,
                            format!("[{}] items={:?}", kind.label(), items),
                        );
                        match client.bidirectional_streaming_call(items).await {
                            Ok(resps) => {
                                for (i, resp) in resps.iter().enumerate() {
                                    push_log(
                                        &mut logs,
                                        &mut next_log_id,
                                        LogLevel::Res,
                                        format!("#{} {}", i + 1, format_talk_response(resp)),
                                    );
                                }
                            }
                            Err(err) => {
                                had_error = true;
                                push_log(&mut logs, &mut next_log_id, LogLevel::Err, format_error(&err));
                            }
                        }
                    }
                }
            }

            if had_error {
                status.set(RunStatus::Error);
            } else {
                status.set(RunStatus::Success);
            }
        });
    };

    let (status_text, status_class) = match *status.read() {
        RunStatus::Idle => ("Ready", "badge"),
        RunStatus::Running => ("Running...", "badge badge-busy"),
        RunStatus::Success => ("Success", "badge badge-ok"),
        RunStatus::Error => ("Error", "badge badge-err"),
    };

    rsx! {
        style { {STYLE_CSS} }
        div { class: "app-shell",
            header { class: "header",
                div { class: "header-title",
                    h1 { "Hello gRPC — Dioxus Desktop" }
                    span { class: "badge", "{platform}" }
                }
                span { class: "{status_class}", "{status_text}" }
            }

            section { class: "card",
                div { class: "form-grid",
                    div { class: "field",
                        label { "Server Host" }
                        input {
                            r#type: "text",
                            value: "{host}",
                            placeholder: "localhost",
                            disabled: is_running,
                            oninput: move |evt| host.set(evt.value()),
                        }
                    }
                    div { class: "field",
                        label { "Port" }
                        input {
                            r#type: "number",
                            value: "{port_text}",
                            placeholder: "9996",
                            disabled: is_running,
                            oninput: move |evt| port_text.set(evt.value()),
                        }
                    }
                    div { class: "field",
                        label { "Timeout (s)" }
                        input {
                            r#type: "number",
                            value: "{timeout_text}",
                            placeholder: "15",
                            disabled: is_running,
                            oninput: move |evt| timeout_text.set(evt.value()),
                        }
                    }
                    label { class: "tls-toggle",
                        input {
                            r#type: "checkbox",
                            checked: *use_tls.read(),
                            disabled: is_running,
                            onchange: move |evt| use_tls.set(evt.checked()),
                        }
                        span { "TLS" }
                    }
                }

                if *use_tls.read() {
                    div { class: "tls-grid",
                        div { class: "field",
                            label { "TLS Server Name" }
                            input {
                                r#type: "text",
                                value: "{tls_domain}",
                                placeholder: "hello.grpc.io",
                                disabled: is_running,
                                oninput: move |evt| tls_domain.set(evt.value()),
                            }
                        }
                        div { class: "field",
                            label { "Cert Base Path (myssl_root.cer)" }
                            input {
                                r#type: "text",
                                value: "{cert_base_path}",
                                placeholder: "Default: /var/hello_grpc/client_certs",
                                disabled: is_running,
                                oninput: move |evt| cert_base_path.set(evt.value()),
                            }
                        }
                    }
                }

                div { class: "endpoint-hint", "Target: {endpoint_preview}" }
            }

            section { class: "card",
                div { class: "actions-bar",
                    button {
                        class: "btn btn-primary",
                        disabled: is_running,
                        onclick: move |_| trigger_rpcs(vec![
                            RpcKind::Unary,
                            RpcKind::ServerStreaming,
                            RpcKind::ClientStreaming,
                            RpcKind::BidirectionalStreaming,
                        ]),
                        "Run All 4 RPCs"
                    }
                    button {
                        class: "btn",
                        disabled: is_running,
                        onclick: move |_| trigger_rpcs(vec![RpcKind::Unary]),
                        "Unary"
                    }
                    button {
                        class: "btn",
                        disabled: is_running,
                        onclick: move |_| trigger_rpcs(vec![RpcKind::ServerStreaming]),
                        "Server Stream"
                    }
                    button {
                        class: "btn",
                        disabled: is_running,
                        onclick: move |_| trigger_rpcs(vec![RpcKind::ClientStreaming]),
                        "Client Stream"
                    }
                    button {
                        class: "btn",
                        disabled: is_running,
                        onclick: move |_| trigger_rpcs(vec![RpcKind::BidirectionalStreaming]),
                        "Bidirectional"
                    }
                    button {
                        class: "btn btn-ghost",
                        disabled: is_running,
                        onclick: move |_| {
                            logs.write().clear();
                            status.set(RunStatus::Idle);
                        },
                        "Clear"
                    }
                }
            }

            section { class: "card log-card",
                div { class: "log-header",
                    h2 { "RPC Activity Log" }
                    span { class: "badge", "{logs.read().len()} entries" }
                }
                div { class: "log-list",
                    if logs.read().is_empty() {
                        div { class: "log-empty",
                            "Start any hello-grpc server on port 9996, then click \"Run All 4 RPCs\"."
                        }
                    } else {
                        for entry in logs.read().iter() {
                            div { key: "{entry.id}", class: "log-row",
                                span { class: "log-time", "{entry.time}" }
                                span { class: "{entry.level.css_class()}", "{entry.level.label()}" }
                                span { "{entry.message}" }
                            }
                        }
                    }
                }
            }
        }
    }
}
