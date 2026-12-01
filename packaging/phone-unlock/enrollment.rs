// SPDX-License-Identifier: GPL-3.0-or-later

use pam_nectarlink_phone_unlock::{
    DEFAULT_ENROLLMENT_DIR, Enrollment, EnrollmentStore, account_name, require_root,
};
use std::io::{self, BufRead, Read};
use std::path::Path;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    require_root()?;
    // pkexec provides the invoking account. Never take the target UID or a
    // store path from the enrollment data.
    let uid: u32 = std::env::var("PKEXEC_UID")?.parse()?;
    account_name(uid)?;
    let store = EnrollmentStore::open(Path::new(DEFAULT_ENROLLMENT_DIR))?;
    let args: Vec<_> = std::env::args().skip(1).collect();
    match args.as_slice() {
        [operation] if operation == "enroll" => {
            let mut input = io::stdin().lock();
            let mut fingerprint = String::new();
            input.by_ref().take(129).read_line(&mut fingerprint)?;
            let enrollment = Enrollment::read(input)?;
            if enrollment.uid != uid || uid == 0 {
                return Err("the enrollment belongs to a different account".into());
            }
            store.enroll(&enrollment, fingerprint.trim())?;
        }
        [operation] if operation == "revoke" && uid != 0 => store.revoke(uid)?,
        _ => return Err("expected enroll or revoke for the calling account".into()),
    }
    Ok(())
}
