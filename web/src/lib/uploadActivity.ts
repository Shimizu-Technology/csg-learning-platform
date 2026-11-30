import { useSyncExternalStore } from 'react'

let activeUploads = 0
const listeners = new Set<() => void>()
const notify = () => listeners.forEach(listener => listener())

export function isUploadActive() {
  return activeUploads > 0
}

export function beginUpload() {
  activeUploads += 1
  if (activeUploads === 1) notify()
  return () => {
    activeUploads -= 1
    if (activeUploads === 0) notify()
  }
}

export function trackUpload<Args extends unknown[], Result>(operation: (...args: Args) => Promise<Result>) {
  return async (...args: Args) => {
    const finish = beginUpload()
    try {
      return await operation(...args)
    } finally {
      finish()
    }
  }
}

function subscribe(listener: () => void) {
  listeners.add(listener)
  return () => { listeners.delete(listener) }
}

export function useUploadInProgress() {
  return useSyncExternalStore(subscribe, isUploadActive, () => false)
}
