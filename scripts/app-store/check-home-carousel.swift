@main struct CheckHomeCarousel {
  static func main() {
    // There is intentionally no audio/mute input: the same timeline drives
    // a silent photo album, an attached soundtrack and a video with speech.
    func slide(_ index: Int, active: Bool = true, touching: Bool = false,
               video: Bool = false, paused: Bool = false) -> CaptroCarouselSchedule {
      CaptroCarouselSchedule(index: index, count: 4, active: active, interacting: touching,
        video: video, paused: paused)
    }
    let first = slide(0)
    precondition(!first.startsPhotoClock(rendered: false))
    precondition(first.startsPhotoClock(rendered: true))
    precondition(first.destination(due: false, candidate: 1, hasPreview: true) == nil)
    precondition(first.destination(due: true, candidate: 1, hasPreview: false) == nil)
    precondition(first.destination(due: true, candidate: 1, hasPreview: true) == 1)
    let second = slide(1)
    precondition(second.nextCandidate(skipping: []) == 2)
    precondition(second.destination(due: true, candidate: 2, hasPreview: true) == 2)
    let video = slide(2, video: true)
    precondition(!video.startsPhotoClock(rendered: true))
    precondition(video.destination(due: false, candidate: 3, hasPreview: true) == nil)
    precondition(video.destination(due: true, candidate: 3, hasPreview: true) == 3)
    precondition(slide(2, video: true, paused: true).destination(due: true, candidate: 3, hasPreview: true) == nil)
    precondition(slide(3).nextCandidate(skipping: []) == nil)
    precondition(!slide(0, touching: true).startsPhotoClock(rendered: true))
    precondition(slide(0, touching: true).destination(due: true, candidate: 1, hasPreview: true) == nil)
    precondition(!slide(0, active: false).startsPhotoClock(rendered: true))
    precondition(slide(0, active: false).destination(due: true, candidate: 1, hasPreview: true) == nil)
    precondition(first.nextCandidate(skipping: [1]) == 2)
    precondition(first.nextCandidate(skipping: [1, 2, 3]) == nil)
    precondition(CaptroCarouselSchedule.isVideo(declared: "video/mp4", urlIsVideo: false))
    precondition(CaptroCarouselSchedule.isVideo(declared: nil, urlIsVideo: true))
    precondition(!CaptroCarouselSchedule.isVideo(declared: "image/jpeg", urlIsVideo: true))
    print("PASS Home carousel focus, touches, photo readiness, mixed media, late/failed previews, last slide and declared video type")
  }
}
