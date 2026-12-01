export const lessonVideoMarker = (id: string | number) => `<div data-lesson-video="${id}"></div>`

export function lessonVideoMarkerId(marker: string): string | undefined {
  return /^<div data-lesson-video="(\d+|draft-[\w-]+)"><\/div>$/.exec(marker.trim())?.[1]
}

export const LESSON_VIDEO_LAYOUTS = [
  { value: 'stacked', label: 'One after another', description: 'A player for each video, above the lesson.' },
  { value: 'playlist', label: 'Playlist', description: 'One player with a list of parts and auto-advance.' },
  { value: 'steps', label: 'With the steps', description: 'Videos play where you place them in the lesson.' },
] as const

export type LessonVideoLayout = (typeof LESSON_VIDEO_LAYOUTS)[number]['value']
