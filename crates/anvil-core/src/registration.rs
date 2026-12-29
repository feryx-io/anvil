//! Keeping a registration alive: what the registrar granted, and when to
//! ask again.

use std::time::Duration;

use sip_core::Response;

/// The expiry, in seconds, a registrar granted in its 2xx: the `expires`
/// parameter on a Contact (RFC 3261 §10.2.4; we register one contact), else
/// the `Expires` header, else what was asked for.
pub(crate) fn granted_expires(response: &Response, asked: u32) -> u32 {
    let from_contact = response
        .headers()
        .get_all("Contact")
        .flat_map(|value| value.split(','))
        .find_map(|contact| {
            contact.split(';').skip(1).find_map(|param| {
                let (name, value) = param.split_once('=')?;
                if name.trim().eq_ignore_ascii_case("expires") {
                    value.trim().trim_matches('"').parse::<u32>().ok()
                } else {
                    None
                }
            })
        });
    from_contact
        .or_else(|| {
            response
                .headers()
                .get("Expires")
                .and_then(|v| v.trim().parse::<u32>().ok())
        })
        .unwrap_or(asked)
}

/// The `Min-Expires` of a 423 Interval Too Brief.
pub(crate) fn min_expires(response: &Response) -> Option<u32> {
    response
        .headers()
        .get("Min-Expires")
        .and_then(|v| v.trim().parse::<u32>().ok())
}

/// When to refresh a registration granted for `granted` seconds: with a
/// tenth of it to spare (at least half of it, and never sooner than five
/// seconds), so a slow answer still lands before it lapses.
pub(crate) fn refresh_after(granted: u32) -> Duration {
    let granted = u64::from(granted);
    let spare = (granted / 10).max(5);
    let at = if granted > spare * 2 {
        granted - spare
    } else {
        granted / 2
    };
    Duration::from_secs(at.max(5))
}

/// How long to wait before the `failures`th retry of a failed refresh:
/// 30 seconds, doubling, at most 5 minutes.
pub(crate) fn retry_after(failures: u32) -> Duration {
    let doublings = failures.saturating_sub(1).min(4);
    Duration::from_secs((30u64 << doublings).min(300))
}

/// `uri` with the account's transport when it names none: a `sip:` URI
/// with no `transport` parameter gets `;transport=tcp` or `;transport=tls`
/// (UDP is the default and is left out), before any headers.
pub(crate) fn with_transport(uri: &str, transport: crate::config::Transport) -> String {
    let token = match transport {
        crate::config::Transport::Udp => return uri.to_string(),
        crate::config::Transport::Tcp => "tcp",
        crate::config::Transport::Tls => "tls",
    };
    let trimmed = uri.trim();
    let (bare, headers) = match trimmed.split_once('?') {
        Some((bare, headers)) => (bare, Some(headers)),
        None => (trimmed, None),
    };
    let lower = bare.to_ascii_lowercase();
    // `sips:` is TLS already; a URI in brackets or naming its transport is
    // left as written.
    if !lower.starts_with("sip:") || lower.contains(";transport=") || bare.contains('>') {
        return uri.to_string();
    }
    match headers {
        Some(h) => format!("{bare};transport={token}?{h}"),
        None => format!("{bare};transport={token}"),
    }
}

/// How long a TCP or TLS connection may sit idle before the pool closes it:
/// past the registration asked for, so a refresh always comes first.
pub(crate) fn stream_idle(register_expires: Duration) -> Duration {
    register_expires.max(Duration::from_secs(60)) + Duration::from_secs(120)
}

/// Wait until the registration is due again: its refresh, or the retry
/// after `failures` failed ones; or, while it stands, until a TCP or TLS
/// connection closes, since the server may have been reaching Anvil down
/// it. A second's pause lets closes that come together count once.
pub(crate) async fn wait_to_register(
    granted: u32,
    failures: u32,
    closed: &mut tokio::sync::watch::Receiver<u64>,
) {
    let wait = if failures == 0 {
        refresh_after(granted)
    } else {
        retry_after(failures)
    };
    tokio::select! {
        () = tokio::time::sleep(wait) => {}
        // While failing, the retry's own delay stands: a connection that
        // cannot be made would otherwise be tried in a loop.
        Ok(()) = closed.changed(), if failures == 0 => {
            tracing::info!("a connection closed; registering again");
            tokio::time::sleep(Duration::from_secs(1)).await;
            closed.borrow_and_update();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use bytes::Bytes;

    #[test]
    fn the_account_s_transport_is_put_into_a_uri_that_names_none() {
        use crate::config::Transport;
        assert_eq!(
            with_transport("sip:d8.example.com", Transport::Tls),
            "sip:d8.example.com;transport=tls"
        );
        assert_eq!(
            with_transport("sip:pbx.example.com:5070;lr", Transport::Tcp),
            "sip:pbx.example.com:5070;lr;transport=tcp"
        );
        assert_eq!(
            with_transport("sip:pbx.example.com?x=1", Transport::Tls),
            "sip:pbx.example.com;transport=tls?x=1"
        );
        // Named already, TLS by scheme, in brackets, or UDP: as written.
        for (uri, t) in [
            ("sip:pbx.example.com:5061;transport=TLS", Transport::Tls),
            ("sips:pbx.example.com", Transport::Tls),
            ("<sip:pbx.example.com>", Transport::Tls),
            ("sip:pbx.example.com", Transport::Udp),
        ] {
            assert_eq!(with_transport(uri, t), uri);
        }
    }

    #[test]
    fn a_stream_outlasts_the_registration() {
        assert_eq!(
            stream_idle(Duration::from_secs(3600)),
            Duration::from_secs(3720)
        );
        assert!(stream_idle(Duration::from_secs(1)) > Duration::from_secs(60));
    }

    #[tokio::test(start_paused = true)]
    async fn a_closed_connection_brings_the_registration_forward() {
        let (tx, mut rx) = tokio::sync::watch::channel(0u64);
        rx.borrow_and_update();
        let started = tokio::time::Instant::now();
        let waiting = tokio::spawn(async move {
            wait_to_register(3600, 0, &mut rx).await;
            rx
        });
        tokio::time::sleep(Duration::from_secs(10)).await;
        tx.send_modify(|n| *n += 1);
        let _rx = waiting.await.unwrap();
        let waited = started.elapsed();
        assert!(waited < Duration::from_secs(15), "{waited:?}");

        // While failing, the retry's delay stands.
        let (tx, mut rx) = tokio::sync::watch::channel(0u64);
        rx.borrow_and_update();
        let started = tokio::time::Instant::now();
        let waiting = tokio::spawn(async move { wait_to_register(3600, 1, &mut rx).await });
        tokio::time::sleep(Duration::from_secs(1)).await;
        tx.send_modify(|n| *n += 1);
        waiting.await.unwrap();
        assert_eq!(started.elapsed(), retry_after(1));
    }

    fn response(headers: &str) -> Response {
        let raw = format!(
            "SIP/2.0 200 OK\r\nVia: SIP/2.0/UDP 127.0.0.1:5060;branch=z9hG4bK1\r\n\
             From: <sip:alice@example.com>;tag=a\r\nTo: <sip:alice@example.com>;tag=b\r\n\
             Call-ID: reg-1\r\nCSeq: 1 REGISTER\r\n{headers}Content-Length: 0\r\n\r\n"
        );
        sip_parse::parse_response(&Bytes::from(raw)).expect("a valid response")
    }

    #[test]
    fn the_contact_expires_is_what_was_granted() {
        let r = response("Contact: <sip:alice@192.0.2.1:5060>;expires=600\r\nExpires: 3600\r\n");
        assert_eq!(granted_expires(&r, 3600), 600);
    }

    #[test]
    fn the_expires_header_is_used_without_a_contact_parameter() {
        let r = response("Contact: <sip:alice@192.0.2.1:5060>\r\nExpires: 1800\r\n");
        assert_eq!(granted_expires(&r, 3600), 1800);
    }

    #[test]
    fn what_was_asked_is_assumed_when_the_registrar_says_nothing() {
        let r = response("");
        assert_eq!(granted_expires(&r, 3600), 3600);
    }

    #[test]
    fn a_423_says_the_shortest_expiry_allowed() {
        let r = response("Min-Expires: 300\r\n");
        assert_eq!(min_expires(&r), Some(300));
        assert_eq!(min_expires(&response("")), None);
    }

    #[test]
    fn a_refresh_leaves_time_to_spare() {
        assert_eq!(refresh_after(3600), Duration::from_secs(3240));
        assert_eq!(refresh_after(120), Duration::from_secs(108));
        assert_eq!(refresh_after(60), Duration::from_secs(54));
        assert_eq!(refresh_after(10), Duration::from_secs(5));
        assert_eq!(refresh_after(0), Duration::from_secs(5));
    }

    #[test]
    fn a_failed_refresh_backs_off_to_five_minutes() {
        let waits: Vec<u64> = (1..=7).map(|n| retry_after(n).as_secs()).collect();
        assert_eq!(waits, vec![30, 60, 120, 240, 300, 300, 300]);
    }
}
