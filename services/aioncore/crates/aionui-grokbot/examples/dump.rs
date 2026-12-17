//! Live smoke test against the real Grok Bot install.
//!
//! ```sh
//! cargo run -p aionui-grokbot --example dump
//! ```
//!
//! Prints the mirror exactly as a client would receive it. Safe: reads only.

use aionui_grokbot::{GrokBotService, Store};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let service = GrokBotService::new(Store::locate());

    println!("store      : {}", service.store().dir().display());
    println!("present    : {}", service.store().exists());

    let control = service.control();
    println!(
        "app_running: {}  controllable: {}  port: {:?}  blocked: {:?}",
        control.app_running,
        control.controllable,
        control.control_port,
        control.blocked_reason.map(|reason| reason.code())
    );

    let roster = service.roster()?;
    println!(
        "\n{} sections, {} bots, {} unread, fingerprint {}",
        roster.sections.len(),
        roster.agents.len(),
        roster.unread_total,
        roster.fingerprint
    );
    for section in &roster.sections {
        println!(
            "\n  ## {} ({} bots, {} unread)",
            section.name, section.agent_count, section.unread_count
        );
        for agent in roster.agents.iter().filter(|agent| agent.section_id == section.id) {
            println!(
                "     - {:<10} {:<28} unread={} avatar={:?}/{:?}",
                agent.name, agent.description, agent.unread_count, agent.avatar_shape, agent.avatar_color
            );
            if let Some(preview) = &agent.last_message_preview {
                println!("       last: {preview}");
            }
        }
    }

    if let Some(selected) = &roster.selected_agent_id {
        let transcript = service.transcript(selected)?;
        println!(
            "\ntranscript for {selected}: {} entries (truncated: {})",
            transcript.entries.len(),
            transcript.truncated
        );
        for entry in transcript.entries.iter().rev().take(6).rev() {
            println!("  [{}] {:<7} {}", entry.seq, entry.role, entry.text);
        }
    }

    Ok(())
}
