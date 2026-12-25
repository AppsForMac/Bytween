use std::{
    io::{self, BufRead, Write},
    path::PathBuf,
    time::{Duration, Instant},
};
use wireferry::{
    config::Config,
    model::{Shared, Status},
    send::{self, Target},
};
fn main() {
    #[cfg(target_os = "android")]
    wireferry::platform::init(
        wireferry::platform::Paths {
            data: "/data/local/tmp/wflab/data".into(),
            logs: "/data/local/tmp/wflab/logs".into(),
            downloads: "/sdcard/Download".into(),
        },
        "Sender".into(),
    );
    let shared = Shared::open(Config {
        uuid: "bench-sender".into(),
        name: "Sender".into(),
        ..Config::default()
    });
    println!("Ready");
    io::stdout().flush().unwrap();
    for line in io::stdin().lock().lines() {
        let case = line.unwrap();
        if !matches!(
            case.as_str(),
            "medium" | "large" | "big" | "batch" | "batch64" | "docs" | "photos" | "warm"
        ) {
            break;
        }
        let root = PathBuf::from("/sdcard/Download").join(&case);
        let mut files: Vec<_> = std::fs::read_dir(root)
            .unwrap()
            .map(|x| x.unwrap().path())
            .filter(|x| x.extension().is_some_and(|s| s == "bin"))
            .collect();
        files.sort();
        assert!(!files.is_empty());
        let target = Target {
            uuid: "bench-receiver".into(),
            name: "Receiver".into(),
            addrs: vec!["10.0.2.2:41817".parse().unwrap()],
        };
        let begin = Instant::now();
        let job = send::send(&shared, target, files);
        while !job.status().is_finished() {
            std::thread::sleep(Duration::from_millis(1));
        }
        let seconds = begin.elapsed().as_secs_f64();
        assert_eq!(job.status(), Status::Done);
        println!("{seconds}");
        io::stdout().flush().unwrap();
    }
}
