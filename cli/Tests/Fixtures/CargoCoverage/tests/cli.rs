use std::process::Command;

#[test]
fn runs_tool() {
    let output = Command::new(env!("CARGO_BIN_EXE_tool")).output().unwrap();
    assert_eq!(String::from_utf8(output.stdout).unwrap(), "2\n");
}

#[test]
fn runs_main() {
    let output = Command::new(env!("CARGO_BIN_EXE_cov-fixture")).output().unwrap();
    assert_eq!(String::from_utf8(output.stdout).unwrap(), "5\n");
}
