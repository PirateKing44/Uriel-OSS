//! Debug helper: dump exactly what the control probe sees.
//!
//! ```sh
//! cargo run -p aionui-grokbot --example probe
//! ```

use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4, TcpStream};
use std::time::Duration;

fn main() {
    let port: u16 = std::env::args().nth(1).and_then(|raw| raw.parse().ok()).unwrap_or(9334);
    println!("probing 127.0.0.1:{port}");

    let addr = SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port));
    let mut stream = match TcpStream::connect_timeout(&addr, Duration::from_millis(3000)) {
        Ok(stream) => stream,
        Err(error) => return println!("connect failed: {error}"),
    };
    stream.set_read_timeout(Some(Duration::from_millis(3000))).unwrap();
    let request = format!("GET /json/list HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
    stream.write_all(request.as_bytes()).unwrap();

    let mut raw = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(read) => raw.extend_from_slice(&chunk[..read]),
            Err(error) => {
                println!("read stopped: {error}");
                break;
            }
        }
    }

    let body = String::from_utf8_lossy(&raw).into_owned();
    println!("--- raw ---\n{body}\n--- end ---");
    let compact: String = body.chars().filter(|c| !c.is_whitespace()).collect();
    println!("bytes           : {}", raw.len());
    println!("title fragment  : {}", compact.contains("\"title\":\"GrokBot\""));
    println!("page fragment   : {}", compact.contains("/devtools/page/"));
    if let Some(at) = compact.find("\"title\"") {
        println!(
            "context         : {}",
            &compact[at.saturating_sub(40)..(at + 80).min(compact.len())]
        );
    }
}
