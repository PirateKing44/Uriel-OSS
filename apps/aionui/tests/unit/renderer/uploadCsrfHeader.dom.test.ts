/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Regression tests for WebUI multipart uploads being rejected with
 * 403 CSRF_INVALID: dropped or pasted chat attachments and voice input post
 * through raw XHR, which bypasses httpBridge's CSRF double-submit header.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { uploadFileViaHttp } from '@/renderer/services/FileService';
import { transcribeAudioBlob } from '@/renderer/services/SpeechToTextService';

type XhrListener = () => void;
type WindowWithPort = { __backendPort?: number };

class FakeXMLHttpRequest {
  static instances: FakeXMLHttpRequest[] = [];

  url = '';
  status = 0;
  statusText = '';
  responseText = '';
  headers: Record<string, string> = {};
  upload = { addEventListener: () => {} };

  private listeners: Record<string, XhrListener> = {};

  open(_method: string, url: string) {
    this.url = url;
  }

  setRequestHeader(name: string, value: string) {
    this.headers[name] = value;
  }

  addEventListener(name: string, listener: XhrListener) {
    this.listeners[name] = listener;
  }

  send() {
    FakeXMLHttpRequest.instances.push(this);
  }

  respond(status: number, responseText: string) {
    this.status = status;
    this.responseText = responseText;
    this.listeners.load?.();
  }
}

const waitForRequest = async (): Promise<FakeXMLHttpRequest> => {
  for (let i = 0; i < 20 && FakeXMLHttpRequest.instances.length === 0; i++) {
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
  const xhr = FakeXMLHttpRequest.instances[0];
  expect(xhr, 'expected an upload XHR').toBeDefined();
  return xhr;
};

const uploadFile = async () => {
  const pending = uploadFileViaHttp(new File(['photo'], 'photo.png', { type: 'image/png' }), 'conv-1');
  const xhr = await waitForRequest();
  xhr.respond(200, JSON.stringify({ success: true, data: '/tmp/aionui/photo.png' }));
  await expect(pending).resolves.toBe('/tmp/aionui/photo.png');
  return xhr;
};

const transcribe = async () => {
  const pending = transcribeAudioBlob(new Blob(['audio'], { type: 'audio/webm' }));
  const xhr = await waitForRequest();
  xhr.respond(200, JSON.stringify({ success: true, data: { text: 'hello' } }));
  await expect(pending).resolves.toEqual({ text: 'hello' });
  return xhr;
};

describe('multipart uploads attach the Core CSRF header', () => {
  beforeEach(() => {
    FakeXMLHttpRequest.instances = [];
    vi.stubGlobal('XMLHttpRequest', FakeXMLHttpRequest);
    delete (window as WindowWithPort).__backendPort;
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
    delete (window as WindowWithPort).__backendPort;
  });

  it('sends x-csrf-token with chat attachment uploads in WebUI', async () => {
    vi.spyOn(document, 'cookie', 'get').mockReturnValue('other=1; aionui-csrf-token=upload-csrf');
    const xhr = await uploadFile();
    expect(xhr.url).toBe('/api/fs/upload');
    expect(xhr.headers['x-csrf-token']).toBe('upload-csrf');
  });

  it('sends x-csrf-token with speech-to-text uploads in WebUI', async () => {
    vi.spyOn(document, 'cookie', 'get').mockReturnValue('aionui-csrf-token=stt-csrf');
    const xhr = await transcribe();
    expect(xhr.url).toBe('/api/stt');
    expect(xhr.headers['x-csrf-token']).toBe('stt-csrf');
  });

  it('omits the header when no CSRF cookie is present', async () => {
    vi.spyOn(document, 'cookie', 'get').mockReturnValue('');
    const xhr = await uploadFile();
    expect(xhr.headers).not.toHaveProperty('x-csrf-token');
  });

  it('never forwards a CSRF cookie to the desktop backend', async () => {
    (window as WindowWithPort).__backendPort = 25808;
    vi.spyOn(document, 'cookie', 'get').mockReturnValue('aionui-csrf-token=remote-csrf');
    const uploadXhr = await uploadFile();
    FakeXMLHttpRequest.instances = [];
    const sttXhr = await transcribe();
    expect(uploadXhr.headers).not.toHaveProperty('x-csrf-token');
    expect(sttXhr.headers).not.toHaveProperty('x-csrf-token');
  });
});
