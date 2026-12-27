import Foundation

@MainActor
public enum MediaVideoRendererFactory {
	public static func makeDemandRenderer() -> any MediaVideoPresentation {
		#if targetEnvironment(simulator)
		return SimulatorVisibleVideoRenderer()
		#else
		return SampleBufferVideoRenderer()
		#endif
	}
}
