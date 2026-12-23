use std::sync::atomic::{AtomicU32, Ordering};

use hello_grpc_rust::common::conn::{RETRY_MAX_ATTEMPTS, call_with_retry};
use hello_grpc_rust::common::utils::{HELLOS, random_id, thanks};
use tonic::{Code, Status};

#[tokio::test]
async fn call_with_retry_succeeds_after_transient_unavailable() {
    let attempts = AtomicU32::new(0);
    let result = call_with_retry("TestTalk", || {
        let count = attempts.fetch_add(1, Ordering::SeqCst) + 1;
        async move {
            if count < 3 {
                Err(Status::unavailable("temporarily down"))
            } else {
                Ok("ok")
            }
        }
    })
    .await;

    assert_eq!(result.unwrap(), "ok");
    assert_eq!(attempts.load(Ordering::SeqCst), 3);
}

#[tokio::test]
async fn call_with_retry_does_not_retry_non_retryable_status() {
    let attempts = AtomicU32::new(0);
    let err = call_with_retry::<(), _, _>("TestTalk", || {
        attempts.fetch_add(1, Ordering::SeqCst);
        async move { Err(Status::invalid_argument("bad input")) }
    })
    .await
    .unwrap_err();

    assert_eq!(err.code(), Code::InvalidArgument);
    assert_eq!(attempts.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn call_with_retry_exhausts_max_attempts_on_unavailable() {
    let attempts = AtomicU32::new(0);
    let err = call_with_retry::<(), _, _>("TestTalk", || {
        attempts.fetch_add(1, Ordering::SeqCst);
        async move { Err(Status::unavailable("still down")) }
    })
    .await
    .unwrap_err();

    assert_eq!(err.code(), Code::Unavailable);
    assert_eq!(attempts.load(Ordering::SeqCst), RETRY_MAX_ATTEMPTS);
}

#[test]
fn thanks_returns_default_for_unknown_key() {
    assert_eq!(thanks("Hello"), "Thank you very much");
    assert_eq!(thanks("UnknownGreeting"), "Thank you");
}

#[test]
fn random_id_covers_inclusive_range() {
    let mut seen_max = false;
    for _ in 0..500 {
        let v: i32 = random_id(5).parse().unwrap();
        assert!((0..=5).contains(&v));
        assert!(v < HELLOS.len() as i32);
        if v == 5 {
            seen_max = true;
        }
    }
    assert!(seen_max, "random_id(5) should be able to produce 5");
}
