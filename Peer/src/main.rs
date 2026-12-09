//! Encrypted ordered transport only. The editor owns invitations, document state and UI.
//! stdin/stdout are private pipes; neither invites nor document payloads are logged.
use anyhow::{anyhow, ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use iroh::{endpoint::{presets, Connection}, Endpoint, EndpointAddr, SecretKey, TransportAddr};
use serde_json::{json, Value};
use std::{collections::HashMap, sync::{Arc, Mutex}, time::Duration};
use tokio::{io::{AsyncBufReadExt, AsyncWriteExt, BufReader}, sync::mpsc, time::timeout};

const ALPN: &[u8] = b"studio.creativeroom/document/1";
const STATUS_ALPN: &[u8] = b"studio.creativeroom/status/1";
const LIMIT: usize = 64 << 20;
type Peers = Arc<Mutex<HashMap<String, mpsc::Sender<Vec<u8>>>>>;
type Output = mpsc::Sender<Value>;

// Negotiated with the editor. JSON stays on the private process pipe while
// large media crosses the network as raw bytes. Old peers keep their JSON frames.
fn wire_packet(cmd: &Value) -> Result<Vec<u8>> {
    let packet = &cmd["packet"];
    if cmd["binaryMedia"] != true || packet["mediaBlock"].is_null() {
        return Ok(serde_json::to_vec(packet)?);
    }
    let block = &packet["mediaBlock"]["_0"];
    let mut bytes = vec![0];
    for key in ["index", "offset", "total"] {
        let n = u32::try_from(block[key].as_u64().context("Missing block field")?)?;
        bytes.extend(n.to_be_bytes());
    }
    let expanded = u32::try_from(block["expandedSize"].as_u64().unwrap_or(0))?;
    bytes.extend(expanded.to_be_bytes());
    STANDARD.decode_vec(block["data"].as_str().context("Missing block data")?, &mut bytes)?;
    ensure!(bytes.len() <= 17 + (256 << 10), "Oversized block");
    Ok(bytes)
}

fn read_packet(bytes: &[u8]) -> Result<Value> {
    if bytes.first() != Some(&0) { return Ok(serde_json::from_slice(bytes)?); }
    ensure!((17..=17 + (256 << 10)).contains(&bytes.len()), "Invalid media block");
    let field = |offset| u32::from_be_bytes(bytes[offset..offset + 4].try_into().unwrap());
    let mut block = json!({"index":field(1), "offset":field(5), "total":field(9),
                           "data":STANDARD.encode(&bytes[17..])});
    if field(13) > 0 { block["expandedSize"] = json!(field(13)); }
    Ok(json!({"mediaBlock":{"_0":block}}))
}

async fn pipe(conn: Connection, host: bool, secret: Arc<String>, comment_secret: Option<Arc<String>>, peers: Peers, out: Output) -> Result<()> {
    let (mut send, mut recv) = timeout(Duration::from_secs(12), async {
        if host { conn.accept_bi().await } else { conn.open_bi().await }
    }).await??;
    // The cryptographic endpoint ID authenticates the host; the invite capability authorizes guests.
    let mut commenter = false;
    if host {
        let mut key = [0u8;32];
        timeout(Duration::from_secs(10), recv.read_exact(&mut key)).await??;
        commenter = comment_secret.as_ref().is_some_and(|s| key == s.as_bytes());
        ensure!(commenter || key == secret.as_bytes(), "Invalid invitation");
        send.write_all(b"Y").await?;
    } else {
        send.write_all(secret.as_bytes()).await?;
        let mut ack = [0u8;1];
        timeout(Duration::from_secs(12), recv.read_exact(&mut ack)).await??;
        ensure!(ack == *b"Y", "Invitation expired");
    }
    let id = conn.remote_id().to_string();
    let (tx,mut rx) = mpsc::channel::<Vec<u8>>(128);
    {
        let mut map = peers.lock().unwrap();
        ensure!(!map.contains_key(&id), "Already connected");
        map.insert(id.clone(), tx);
    }
    out.send(json!({"kind":"up","id":id,"commenter":commenter})).await?;
    let read = async {
        loop {
            let mut len = [0;4]; recv.read_exact(&mut len).await?;
            let n = u32::from_be_bytes(len) as usize;
            ensure!(n > 0 && n <= LIMIT, "Invalid packet size");
            let mut data = vec![0; n]; recv.read_exact(&mut data).await?;
            out.send(json!({"kind":"message","id":id,"packet":read_packet(&data)?})).await?;
        }
        #[allow(unreachable_code)] Ok::<(),anyhow::Error>(())
    };
    let write = async {
        while let Some(data) = rx.recv().await {
            send.write_all(&(data.len() as u32).to_be_bytes()).await?;
            send.write_all(&data).await?;
        }
        Ok::<(),anyhow::Error>(())
    };
    tokio::select! { _ = read => {}, _ = write => {} }
    peers.lock().unwrap().remove(&id);
    conn.close(0u32.into(), b"Left");
    let _ = out.send(json!({"kind":"down","id":id})).await;
    Ok(())
}

// A persisted invitation can contain a retired direct socket after the host restarts.
// Give relay registration/address lookup a chance to converge before declaring it offline.
async fn connect_retry(ep: &Endpoint, addr: EndpointAddr, alpn: &[u8], seconds: u64) -> Result<Connection> {
    for attempt in 0..3 {
        if let Ok(Ok(conn)) = timeout(Duration::from_secs(seconds), ep.connect(addr.clone(), alpn)).await {
            return Ok(conn);
        }
        if attempt < 2 { tokio::time::sleep(Duration::from_millis(500)).await; }
    }
    Err(anyhow!("Host unavailable"))
}

#[tokio::main(worker_threads=2)]
async fn main() {
    if let Err(e) = run().await {
        println!("{}",json!({"kind":"error","detail":e.to_string()}));
    }
}

async fn run() -> Result<()> {
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    let init: Value = serde_json::from_str(&lines.next_line().await?.context("Missing setup")?)?;
    let secret = Arc::new(init["secret"].as_str().context("Missing invite")?.to_owned());
    ensure!(secret.len() == 32 && secret.bytes().all(|b| b.is_ascii_hexdigit()), "Invalid invite");
    let comment_secret = init["commentSecret"].as_str().map(|s| Arc::new(s.to_owned()));
    let host = init["kind"] == "host";
    let mut builder = Endpoint::builder(presets::N0);
    if host {
        builder = builder.alpns(vec![ALPN.to_vec(), STATUS_ALPN.to_vec()]);
        if let Some(key) = init["identityKey"].as_str() { builder = builder.secret_key(key.parse::<SecretKey>()?); }
    }
    if std::env::var_os("CREATIVEROOM_TEST_RELAY_ONLY").is_some() { builder = builder.clear_ip_transports(); }
    let ep = builder.bind().await?;
    let peers = Peers::default();
    let (out, mut output) = mpsc::channel::<Value>(64);
    tokio::spawn(async move {
        let mut stdout = tokio::io::stdout();
        while let Some(event) = output.recv().await {
            let mut bytes = serde_json::to_vec(&event).unwrap(); bytes.push(b'\n');
            if stdout.write_all(&bytes).await.is_err() || stdout.flush().await.is_err() { break; }
        }
    });
    if host {
        let (ep, peers, out) = (ep.clone(), peers.clone(), out.clone());
        tokio::spawn(async move {
            let _ = timeout(Duration::from_secs(5), ep.online()).await;
            let addr = ep.addr();
            let _ = out.send(json!({"kind":"ready","route":serde_json::to_string(&addr).unwrap(),"relay":addr.relay_urls().next().is_some()})).await;
            while let Some(incoming) = ep.accept().await {
                let (peers, out, secret, comment_secret) = (peers.clone(), out.clone(), secret.clone(), comment_secret.clone());
                tokio::spawn(async move {
                    if let Ok(Ok(conn)) = timeout(Duration::from_secs(12), async { incoming.await }).await {
                        if conn.alpn() == STATUS_ALPN {
                            // Authenticate availability without joining a room or sending its contents.
                            let _ = timeout(Duration::from_secs(5), async {
                                let (mut send, mut recv) = conn.accept_bi().await?;
                                let mut key = [0u8;32]; recv.read_exact(&mut key).await?;
                                ensure!(key == secret.as_bytes() || comment_secret.as_ref().is_some_and(|s| key == s.as_bytes()), "Invalid invite");
                                send.write_all(b"Y").await?;
                                send.finish()?;
                                let _ = send.stopped().await;
                                Ok::<(), anyhow::Error>(())
                            }).await;
                            conn.close(0u32.into(), b"Status checked");
                        } else { let _ = pipe(conn,true,secret,comment_secret,peers,out).await; }
                    }
                });
            }
        });
    } else {
        let addr: EndpointAddr = serde_json::from_str(init["route"].as_str().context("Invalid invite address")?)?;
        let defaults = iroh::defaults::prod::default_relay_map();
        ensure!(addr.addrs.len() <= 64 && addr.addrs.iter().all(|a| match a {
            TransportAddr::Relay(url) => defaults.get(url).is_some(),
            TransportAddr::Ip(_) => true, _ => false
        }), "Unknown invitation address");
        let probe = init["kind"] == "probe";
        let (ep, peers, out) = (ep.clone(), peers.clone(), out.clone());
        tokio::spawn(async move {
            let result: Result<()> = async {
                if probe {
                    let conn = connect_retry(&ep, addr, STATUS_ALPN, 4).await?;
                    timeout(Duration::from_secs(3), async {
                        let (mut send, mut recv) = conn.open_bi().await?;
                        send.write_all(secret.as_bytes()).await?;
                        let mut ack = [0u8;1]; recv.read_exact(&mut ack).await?;
                        ensure!(ack == *b"Y", "Invalid invite");
                        Ok::<(), anyhow::Error>(())
                    }).await??;
                    let _ = out.send(json!({"kind":"status","online":true})).await;
                    conn.close(0u32.into(), b"Status checked");
                    Ok(())
                } else {
                    let conn = connect_retry(&ep, addr, ALPN, 12).await?;
                    pipe(conn,false,secret,None,peers,out.clone()).await
                }
            }.await;
            if result.is_err() {
                let event = if probe { json!({"kind":"status","online":false}) }
                    else { json!({"kind":"error","detail":"Could not join. Check that the host has started the session."}) };
                let _ = out.send(event).await;
            }
        });
    }
    while let Some(line) = lines.next_line().await? {
        let cmd: Value = serde_json::from_str(&line)?;
        let id = cmd["id"].as_str().ok_or_else(|| anyhow!("Missing recipient"))?;
        if cmd["kind"] == "drop" { peers.lock().unwrap().remove(id); continue; }
        let data = wire_packet(&cmd)?;
        ensure!(data.len() <= LIMIT, "Message exceeds the 64 MiB transport limit");
        let recipient = peers.lock().unwrap().get(id).cloned();
        if let Some(tx) = recipient {
            // Large assets legitimately fill the outgoing queue. Wait for the
            // QUIC writer to drain it instead of disconnecting a healthy guest.
            if !matches!(timeout(Duration::from_secs(45), tx.send(data)).await, Ok(Ok(()))) {
                let mut map = peers.lock().unwrap();
                if map.get(id).is_some_and(|current| current.same_channel(&tx)) { map.remove(id); }
            }
        }
    }
    ep.close().await;
    Ok(())
}
