use taskbay_live_demo::clamp;

#[test]
fn clamp_bounds() {
    assert_eq!(clamp(5, 0, 10), 5);
    assert_eq!(clamp(-2, 0, 10), 0);
    assert_eq!(clamp(42, 0, 10), 10);
}
