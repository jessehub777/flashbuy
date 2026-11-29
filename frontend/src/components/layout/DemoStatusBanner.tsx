// デモ環境の稼働時間のお知らせ
// API は平日の昼だけ動かしている（夜と土日は費用を抑えるため止めている）。
// 止まっている時間は API が応答しないので、そのことを画面の上に出す。
import { useEffect, useState } from 'react';

type Status = 'checking' | 'running' | 'stopped';

const HOURS = '平日 9:00〜19:00（日本時間）';

export default function DemoStatusBanner() {
  const [status, setStatus] = useState<Status>('checking');

  useEffect(() => {
    // 軽い API を 1 回だけ呼んで、動いているかどうかを確かめる
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 8000);
    fetch('/api/v1/home/top10', { cache: 'no-store', signal: controller.signal })
      .then((res) => setStatus(res.ok ? 'running' : 'stopped'))
      .catch(() => setStatus('stopped'))
      .finally(() => clearTimeout(timer));
    return () => {
      clearTimeout(timer);
      controller.abort();
    };
  }, []);

  if (status === 'stopped') {
    return (
      <div className="bg-flash-dim text-paper text-center font-mono text-[12px] px-4 py-2">
        ただいまデモ環境は停止しています。稼働時間は {HOURS} です。
      </div>
    );
  }

  return (
    <div className="bg-ink-soft text-muted text-center font-mono text-[11px] px-4 py-1.5 border-b border-white/[0.12]">
      デモ環境の稼働時間：{HOURS}。データは毎朝リセットされます。
    </div>
  );
}
