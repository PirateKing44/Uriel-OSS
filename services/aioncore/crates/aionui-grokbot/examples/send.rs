//! Live end-to-end test of the command path.
//!
//! ```sh
//! cargo run -p aionui-grokbot --example send                    # last-opened bot
//! cargo run -p aionui-grokbot --example send -- SampleAgent "hello"    # by name or id
//! ```
//!
//! This sends a real message to a real bot. Safe: Grok Bot is cloud-backed.

use aionui_grokbot::GrokBotService;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args().skip(1);
    let who = args.next();
    let text = args
        .next()
        .unwrap_or_else(|| "Uriel bridge check — no reply needed.".to_string());

    let service = GrokBotService::new(aionui_grokbot::Store::locate());

    let control = service.control();
    println!(
        "control: app_running={} controllable={} window={} port={:?} blocked={:?}",
        control.app_running,
        control.controllable,
        control.window_present,
        control.control_port,
        control.blocked_reason.map(|reason| reason.code())
    );

    if !control.controllable {
        println!("-> enabling control (relaunches Grok Bot, ~5s)…");
        service.enable_control().await?;
        let after = service.control();
        println!(
            "-> now controllable={} window={}",
            after.controllable, after.window_present
        );
    }

    let roster = service.roster()?;
    // Grok Bot bot names embed the role ("SampleAgent - SampleWorkspace Social Content"), so match
    // loosely: by id prefix, then by name prefix, then anywhere in name/description.
    let agent = match &who {
        Some(needle) => {
            let needle = needle.to_lowercase();
            roster
                .agents
                .iter()
                .find(|agent| agent.id.starts_with(needle.as_str()))
                .or_else(|| {
                    roster
                        .agents
                        .iter()
                        .find(|agent| agent.name.to_lowercase().starts_with(&needle))
                })
                .or_else(|| {
                    roster.agents.iter().find(|agent| {
                        agent.name.to_lowercase().contains(&needle)
                            || agent.description.to_lowercase().contains(&needle)
                    })
                })
                .ok_or_else(|| format!("no bot matching `{needle}`"))?
        }
        None => {
            let id = roster
                .selected_agent_id
                .clone()
                .unwrap_or_else(|| roster.agents.first().map(|agent| agent.id.clone()).unwrap_or_default());
            roster.agent(&id).ok_or("no bot to send to")?
        }
    };
    println!("-> sending to {} ({})", agent.name, agent.id);

    let outcome = service.send_message(&agent.id, &text).await?;
    println!(
        "landed={} seq={:?} opened_agent={} waited={}ms",
        outcome.landed, outcome.seq, outcome.opened_agent, outcome.waited_ms
    );

    if !outcome.landed {
        println!("!! keystroke sent but not confirmed in the transcript");
        std::process::exit(1);
    }
    Ok(())
}
