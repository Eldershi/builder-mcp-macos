import { invoke } from '@tauri-apps/api/core';

// Install the SwiftUI window before loading model archives or creating GPU resources.
await invoke('attach_mac_workspace');
try {
  await import('./native-editor.js');
} catch (error) {
  window.webkit.messageHandlers.builderNative.postMessage({type:'failure', message:String(error)});
}
