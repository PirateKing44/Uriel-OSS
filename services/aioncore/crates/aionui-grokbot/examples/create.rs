//! Live end-to-end test of the create path.
//!
//! ```sh
//! cargo run -p aionui-grokbot --example create               # creates "Uriel Example Bot"
//! cargo run -p aionui-grokbot --example create -- "Ada"      # custom name
//! ```
//!
//! Creates a *real* bot inside the running Grok Bot by driving its own New Bot
//! dialog. Safe to re-run: Grok Bot allows duplicate names.

use aionui_grokbot::GrokBotService;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let name = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "Uriel Example Bot".to_string());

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
    }

    let before = service.roster()?.agents.len();
    println!("-> creating {name:?} (bots before: {before})");

    let agent = service.create_agent(&name, None).await?;
    println!(
        "created id={} name={:?} section={} unread={}",
        agent.id, agent.name, agent.section_id, agent.unread_count
    );

    let after = service.roster()?.agents.len();
    println!("-> bots after: {after}");

    if after <= before {
        println!("!! roster did not grow — create was not confirmed");
        std::process::exit(1);
    }

    // Read state is the app's, so mark-read is best-effort: report, don't fail.
    let read = service.mark_read(&agent.id).await?;
    println!("mark_read performed={read}");
    Ok(())
}
