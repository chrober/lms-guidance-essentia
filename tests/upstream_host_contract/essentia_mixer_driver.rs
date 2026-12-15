// Test-only executable in disposable pinned mixer checkout.
// No copy of scoring or lifecycle logic: call the actual native host.
#[path = "../src/guidance.rs"]
mod guidance;

fn main() {
    let request = serde_json::from_reader(std::io::stdin().lock()).expect("fixture request");
    let response = guidance::score(request);
    serde_json::to_writer(std::io::stdout().lock(), &response).expect("fixture response");
}
