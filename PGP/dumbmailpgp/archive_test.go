package dumbmailpgp

import (
	"bytes"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ProtonMail/go-crypto/openpgp"
)

func TestArchiveRoundTrip(t *testing.T) {
	work := t.TempDir()
	folder := filepath.Join(work, "dumbmail Backup 2026-10-26 1432")
	os.MkdirAll(filepath.Join(folder, "accounts", "me@x.com", "mail", "Work"), 0o700)
	os.WriteFile(filepath.Join(folder, "README.txt"), []byte("hello"), 0o600)
	big := make([]byte, 3<<20)
	for i := range big {
		big[i] = byte(i * 7)
	}
	os.WriteFile(filepath.Join(folder, "accounts", "me@x.com", "mail", "Work", "2024.mbox"), big, 0o600)
	sealed := filepath.Join(work, "backup.tar.gpg")
	if err := SealFolder(folder, sealed, "correct horse"); err != nil {
		t.Fatal(err)
	}
	if err := SealFolder(folder, sealed, "again"); err == nil {
		t.Fatal("overwrote an existing archive")
	}
	if err := SealFolder(folder, filepath.Join(work, "x.gpg"), ""); err == nil {
		t.Fatal("sealed without a passphrase")
	}

	out := t.TempDir()
	if _, err := OpenArchive(sealed, out, "wrong"); err != ErrWrongPassphrase {
		t.Fatalf("wrong passphrase: %v", err)
	}
	top, err := OpenArchive(sealed, out, "correct horse")
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Base(top) != "dumbmail Backup 2026-10-26 1432" {
		t.Fatalf("top folder %q", top)
	}
	got, _ := os.ReadFile(filepath.Join(top, "accounts", "me@x.com", "mail", "Work", "2024.mbox"))
	if len(got) != len(big) || string(got[:1000]) != string(big[:1000]) || string(got[len(got)-1000:]) != string(big[len(big)-1000:]) {
		t.Fatal("mbox changed")
	}
	readme, _ := os.ReadFile(filepath.Join(top, "README.txt"))
	if string(readme) != "hello" {
		t.Fatal("README changed")
	}

	// Tampered: one byte near the end flipped.
	data, _ := os.ReadFile(sealed)
	data[len(data)-30] ^= 0xff
	tampered := filepath.Join(work, "tampered.gpg")
	os.WriteFile(tampered, data, 0o600)
	if _, err := OpenArchive(tampered, t.TempDir(), "correct horse"); err == nil {
		t.Fatal("a tampered archive opened")
	}

	// gpg, if it's here, opens it too.
	if gpg, err := exec.LookPath("gpg"); err == nil {
		home := t.TempDir()
		cmd := exec.Command(gpg, "--homedir", home, "--batch", "--pinentry-mode", "loopback", "--passphrase", "correct horse",
			"--decrypt", "--output", filepath.Join(work, "plain.tar"), sealed)
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("gpg couldn't open it: %v\n%s", err, output)
		}
		list, err := exec.Command("tar", "-tf", filepath.Join(work, "plain.tar")).Output()
		if err != nil || !strings.Contains(string(list), "dumbmail Backup 2026-10-26 1432/README.txt") {
			t.Fatalf("tar listing: %v %s", err, list)
		}
	} else {
		t.Log("gpg not installed; skipped opening the archive with it")
	}
}

func TestSealFile(t *testing.T) {
	work := t.TempDir()
	plain := filepath.Join(work, "2024-03.mbox")
	data := make([]byte, 1<<20+17)
	for i := range data {
		data[i] = byte(i * 13)
	}
	os.WriteFile(plain, data, 0o600)
	sealed := filepath.Join(work, "0001-0003.mbox.gpg")
	if err := SealFile(plain, sealed, "correct horse"); err != nil {
		t.Fatal(err)
	}
	if err := SealFile(plain, sealed, "correct horse"); err == nil {
		t.Fatal("overwrote an existing file")
	}
	if err := SealFile(plain, filepath.Join(work, "x.gpg"), ""); err == nil {
		t.Fatal("sealed without a passphrase")
	}
	if err := SealFile(filepath.Join(work, "missing"), filepath.Join(work, "y.gpg"), "p"); err == nil {
		t.Fatal("sealed a file that isn't there")
	}
	if _, err := os.Stat(filepath.Join(work, "y.gpg")); err == nil {
		t.Fatal("left a file behind after failing")
	}

	open := func(passphrase string) ([]byte, error) {
		in, _ := os.Open(sealed)
		defer in.Close()
		tried := false
		prompt := func(keys []openpgp.Key, symmetric bool) ([]byte, error) {
			if tried {
				return nil, ErrWrongPassphrase
			}
			tried = true
			return []byte(passphrase), nil
		}
		message, err := openpgp.ReadMessage(in, nil, prompt, archiveConfig())
		if err != nil {
			return nil, err
		}
		return io.ReadAll(message.UnverifiedBody)
	}
	if _, err := open("wrong"); err == nil {
		t.Fatal("opened with the wrong passphrase")
	}
	got, err := open("correct horse")
	if err != nil || !bytes.Equal(got, data) {
		t.Fatalf("contents changed: %v", err)
	}

	if gpg, err := exec.LookPath("gpg"); err == nil {
		out := filepath.Join(work, "back.mbox")
		cmd := exec.Command(gpg, "--homedir", t.TempDir(), "--batch", "--pinentry-mode", "loopback", "--passphrase", "correct horse",
			"--decrypt", "--output", out, sealed)
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("gpg couldn't open it: %v\n%s", err, output)
		}
		if back, _ := os.ReadFile(out); !bytes.Equal(back, data) {
			t.Fatal("gpg's copy differs")
		}
	} else {
		t.Log("gpg not installed; skipped opening the file with it")
	}
}
