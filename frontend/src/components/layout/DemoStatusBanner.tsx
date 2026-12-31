// デモ環境の状態のお知らせ
// 費用を抑えるため、API は必要なときだけ手動で起動している。
// 止まっている間は API が応答しないので、そのことを画面の上に出す。
import { useEffect, useState } from 'react';

type Status = 'checking' | 'running' | 'stopped';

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
        ただいまデモ環境は停止中です。費用を抑えるため、必要なときだけ起動しています。
      </div>
    );
  }

  return (
    <div className="bg-ink-soft text-muted text-center font-mono text-[11px] px-4 py-1.5 border-b border-white/[0.12]">
      デモ環境のデータは、起動するたびにリセットされます。
    </div>
  );
}
