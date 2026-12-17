//! Live probe against the Hermes gateways on this host, through the same
//! service code the routes use. Read-only unless `--write` is given, which
//! creates one new Uriel thread on the default profile and sends one short
//! prompt to it (it is never handed off, so nothing reaches Telegram).
//!
//!   cargo run -p aionui-hermes --example live [-- --write]
//!   cargo run -p aionui-hermes --example live -- --archive <session-id>
//!   cargo run -p aionui-hermes --example live -- --media <profile> <title prefix>   (read-only)
//!   cargo run -p aionui-hermes --example live -- --rows <profile> <session-id>      (read-only)

use std::sync::{Arc, Mutex};
use std::time::Duration;

use aionui_hermes::HermesService;
use aionui_hermes::hub::EventSink;
use serde_json::Value;

#[derive(Default)]
struct Printer(Mutex<Vec<(String, Value)>>);

impl EventSink for Printer {
    fn emit(&self, name: &str, data: Value) {
        self.0.lock().unwrap().push((name.to_string(), data));
    }
}

fn short(value: &impl serde::Serialize) -> String {
    let text = serde_json::to_string(value).unwrap();
    text.chars().take(300).collect()
}

#[tokio::main]
async fn main() {
    let write = std::env::args().any(|a| a == "--write");
    let sink = Arc::new(Printer::default());
    let service = HermesService::from_env(sink.clone());
    let args: Vec<String> = std::env::args().collect();
    if let Some(at) = args.iter().position(|a| a == "--media") {
        let profile = args.get(at + 1).expect("--media <profile> <title prefix>");
        let prefix = args.get(at + 2).expect("--media <profile> <title prefix>");
        let threads = service
            .threads(profile, Some(prefix), None, Some(20))
            .await
            .expect("threads");
        let thread = threads
            .threads
            .iter()
            .find(|t| {
                t.title
                    .as_deref()
                    .is_some_and(|title| title.starts_with(prefix.as_str()))
            })
            .expect("thread with that title");
        println!("thread {} {:?}", thread.session_id, thread.title);
        let mut cursor = None;
        let mut found = Vec::new();
        for _ in 0..10 {
            let page = service
                .transcript(profile, &thread.session_id, cursor.as_deref(), Some(200))
                .await
                .expect("transcript");
            for row in page.rows.iter().filter(|r| !r.media.is_empty()) {
                let head: String = row.text.clone().unwrap_or_default().chars().take(160).collect();
                println!("row {:?}: {head:?}", row.row_id);
                found.extend(row.media.iter().cloned());
            }
            match page.next_cursor {
                Some(next) if found.is_empty() => cursor = Some(next),
                _ => break,
            }
        }
        for m in &found {
            let served = service.media_file(profile, &thread.session_id, &m.path).await;
            println!(
                "  {:5} {:44} -> {}",
                m.kind,
                m.name,
                match served {
                    Ok(f) => format!("ok {} inline={}", f.content_type, f.inline),
                    Err(e) => format!("refused {}", e.code()),
                }
            );
        }
        return;
    }
    if let Some(at) = args.iter().position(|a| a == "--rows") {
        // The newest page of a thread exactly as the transcript route maps it.
        let profile = args.get(at + 1).expect("--rows <profile> <session-id>");
        let session = args.get(at + 2).expect("--rows <profile> <session-id>");
        let page = service
            .transcript(profile, session, None, Some(40))
            .await
            .expect("transcript");
        for row in &page.rows {
            let head: String = row
                .text
                .clone()
                .unwrap_or_default()
                .replace('\n', " ⏎ ")
                .chars()
                .take(90)
                .collect();
            println!(
                "{:>7} {:9} {:14} media={} {}{head:?}",
                row.row_id.map_or_else(|| "-".into(), |id| id.to_string()),
                row.role,
                row.notice.as_ref().map_or_else(
                    || row.tool_name.clone().unwrap_or_default(),
                    |n| format!("<{}>", n.category)
                ),
                row.media.len(),
                if row.reasoning.is_some() { "+reasoning " } else { "" },
            );
            if let Some(notice) = &row.notice {
                println!(
                    "        notice kind={} count={:?} title={:?} detail={} chars",
                    notice.kind,
                    notice.count,
                    notice.title,
                    notice.detail.as_ref().map_or(0, |d| d.chars().count())
                );
                for m in &row.media {
                    println!("        file {:5} {}", m.kind, m.path);
                }
            }
        }
        return;
    }
    if let Some(at) = args.iter().position(|a| a == "--archive") {
        let id = args.get(at + 1).expect("--archive <session-id>");
        service.archive("probe", "default", id, true).await.expect("archive");
        println!("archived {id}");
        return;
    }

    let status = service.status().await;
    println!("mode={:?} installed={}", status.mode, status.installed);
    for agent in &status.agents {
        println!(
            "  {:28} state={:12} attachable={} can_start={} fenced={} skew={}",
            agent.profile, agent.state, agent.attachable, agent.can_start, agent.update_fenced, agent.code_skew
        );
    }

    let threads = service.threads("default", None, None, Some(5)).await.expect("threads");
    println!(
        "default threads: {} (next_cursor={})",
        threads.threads.len(),
        threads.next_cursor.is_some()
    );
    for t in &threads.threads {
        println!(
            "  {} {:9} {}",
            t.session_id,
            t.source,
            t.title.clone().unwrap_or_default()
        );
    }
    let telegram = threads
        .threads
        .iter()
        .find(|t| t.source == "telegram")
        .expect("a telegram thread");
    let transcript = service
        .transcript("default", &telegram.session_id, None, Some(6))
        .await
        .expect("transcript");
    let stamps: Vec<Option<i64>> = transcript.rows.iter().map(|r| r.at_ms).collect();
    println!(
        "transcript rows={} stamps(oldest first?)={:?} next={}",
        transcript.rows.len(),
        stamps,
        transcript.next_cursor.is_some()
    );
    let open = service.open("default", &telegram.session_id).await.expect("open");
    println!(
        "open: state={} prompts={} last_seq={}",
        open.execution_state,
        open.prompts.len(),
        open.last_seq
    );
    let commands = service.commands("default").await.expect("commands");
    let names: Vec<&str> = commands.commands.iter().map(|c| c.name.as_str()).collect();
    println!(
        "commands: {} (has /yolo: {}) first: {:?}",
        names.len(),
        names.contains(&"/yolo"),
        &names[..names.len().min(8)]
    );

    let other = service
        .threads("demo-agent", None, None, Some(2))
        .await
        .expect("demo-agent threads");
    println!("demo-agent threads: {}", other.threads.len());

    if !write {
        println!("read-only probe done");
        return;
    }
    let thread = service
        .create_thread("probe", "default", Some("Uriel connection test"))
        .await
        .expect("create");
    println!("created {}", thread.session_id);
    let sent = service
        .send(
            "probe",
            "default",
            &thread.session_id,
            "Connection test from Uriel. Reply with exactly the word PONG and nothing else. Do not use any tools.",
            Some("uriel-probe-1"),
            &[],
        )
        .await
        .expect("send");
    println!("send: {}", short(&sent));
    for _ in 0..90 {
        tokio::time::sleep(Duration::from_secs(1)).await;
        let events = service.events("default", &thread.session_id, 0).expect("events");
        if events.events.iter().any(|e| e.event_type == "message.complete") {
            break;
        }
    }
    let events = service.events("default", &thread.session_id, 0).expect("events");
    let types: Vec<&str> = events.events.iter().map(|e| e.event_type.as_str()).collect();
    println!("event types: {types:?}");
    for e in events.events.iter().filter(|e| {
        matches!(
            e.event_type.as_str(),
            "message.delta" | "message.complete" | "message.start"
        )
    }) {
        println!("  {} {}", e.event_type, short(&e.payload));
    }
    let transcript = service
        .transcript("default", &thread.session_id, None, Some(10))
        .await
        .expect("transcript");
    for row in &transcript.rows {
        println!(
            "  row {} {:?}",
            row.role,
            row.text.as_deref().map(|t| t.chars().take(80).collect::<String>())
        );
    }
    let pushed: Vec<String> = sink.0.lock().unwrap().iter().map(|(n, _)| n.clone()).collect();
    println!("pushed names (deduped): {:?}", {
        let mut p = pushed.clone();
        p.dedup();
        p
    });
}
