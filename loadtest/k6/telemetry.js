// AtmosMonitor ingestion load test (k6, https://k6.io)
//
// 1. Provision simulated devices from the backend repository (tokens are written to loadtest/devices.json here):
//      php artisan atmos:loadtest:devices 200 --output=../atmosmonitor-infra/loadtest/devices.json
//    or, against a cloud deployment, run the same command as a one-off job/task.
// 2. Run, from the repository root:
//      k6 run -e BASE_URL=http://localhost:8080 loadtest/k6/telemetry.js
//      k6 run -e BASE_URL=https://<gateway-fqdn> -e PEAK_RPS=500 loadtest/k6/telemetry.js
//
// The scenario ramps device uploads up to PEAK_RPS requests/s, holds, then ramps down.
// Watch queue depth and the processor's replica count scale out, then back in.
// Compare against the monolith (docker-compose.yml) by pointing BASE_URL at it.
import http from 'k6/http';
import { check } from 'k6';
import { Counter, Trend } from 'k6/metrics';
import { SharedArray } from 'k6/data';

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const PEAK_RPS = Number(__ENV.PEAK_RPS || 100);
const HOLD = __ENV.HOLD || '3m';
const BATCH = Number(__ENV.BATCH || 5);

const devices = new SharedArray('devices', () => JSON.parse(open(__ENV.DEVICES_FILE || '../devices.json')));

// 429s are the per-device limiter doing its job, so don't count them in http_req_failed.
http.setResponseCallback(http.expectedStatuses(202, 429));

const accepted = new Counter('readings_accepted');
const rejected = new Counter('requests_rejected');
const ingestLatency = new Trend('ingest_latency', true);

export const options = {
  scenarios: {
    devices: {
      executor: 'ramping-arrival-rate',
      startRate: 1,
      timeUnit: '1s',
      preAllocatedVUs: Math.max(20, PEAK_RPS),
      maxVUs: PEAK_RPS * 4,
      stages: [
        { target: PEAK_RPS, duration: '1m' },
        { target: PEAK_RPS, duration: HOLD },
        { target: 0, duration: '30s' },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    ingest_latency: ['p(95)<300', 'p(99)<800'],
  },
};

function reading(offsetSeconds) {
  const pm25 = Math.random() < 0.05 ? 60 + Math.random() * 120 : 3 + Math.random() * 30;

  return {
    recorded_at: new Date(Date.now() - offsetSeconds * 1000).toISOString(),
    pm1_0: +(pm25 * 0.7).toFixed(1),
    pm2_5: +pm25.toFixed(1),
    pm10: +(pm25 * 1.4).toFixed(1),
    temperature: +(15 + Math.random() * 15).toFixed(1),
    humidity: +(30 + Math.random() * 50).toFixed(1),
    rssi: -40 - Math.floor(Math.random() * 50),
  };
}

export default function () {
  const device = devices[Math.floor(Math.random() * devices.length)];
  const readings = Array.from({ length: BATCH }, (_, i) => reading(i * 60 + Math.floor(Math.random() * 59)));

  const res = http.post(`${BASE_URL}/api/v1/telemetry`, JSON.stringify({ firmware: 'k6-1.0.0', readings }), {
    headers: {
      Authorization: `Bearer ${device.token}`,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    tags: { name: 'POST /api/v1/telemetry' },
  });

  ingestLatency.add(res.timings.duration);

  // A 429 means the per-device limit is working. Count it, but don't treat it as a failure.
  const ok = check(res, { 'accepted (202)': (r) => r.status === 202 || r.status === 429 });

  if (res.status === 202) {
    accepted.add(res.json('accepted'));
  } else {
    rejected.add(1, { status: String(res.status) });
  }

  if (!ok) {
    console.warn(`HTTP ${res.status}: ${res.body && res.body.slice(0, 200)}`);
  }
}

export function handleSummary(data) {
  return {
    stdout: textSummary(data),
    [__ENV.SUMMARY_FILE || `loadtest/results/summary-${Date.now()}.json`]: JSON.stringify(data, null, 2),
  };
}

function textSummary(data) {
  const m = data.metrics;
  const fmt = (v) => (v === undefined ? 'n/a' : `${v.toFixed(1)} ms`);

  return [
    '',
    `Target:            ${BASE_URL}  (peak ${PEAK_RPS} req/s, batch ${BATCH})`,
    `Requests:          ${m.http_reqs.values.count}  (${m.http_reqs.values.rate.toFixed(1)} req/s)`,
    `Readings accepted: ${m.readings_accepted ? m.readings_accepted.values.count : 0}`,
    `Rejected:          ${m.requests_rejected ? m.requests_rejected.values.count : 0}`,
    `Latency p50/p95/p99: ${fmt(m.ingest_latency.values.med)} / ${fmt(m.ingest_latency.values['p(95)'])} / ${fmt(m.ingest_latency.values['p(99)'])}`,
    `Failed requests:   ${(m.http_req_failed.values.rate * 100).toFixed(2)}%`,
    '',
  ].join('\n');
}
