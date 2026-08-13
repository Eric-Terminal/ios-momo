import Testing
import TunnelCore

@Test("优先 fd 通过 utun 校验后直接使用")
func preferredTunnelFileDescriptor() throws {
    let locator = TunnelFileDescriptorLocator { descriptor in
        descriptor == 42 ? "utun8" : nil
    }

    #expect(try locator.locate(preferredFileDescriptor: 42, candidates: 0 ..< 10) == 42)
}

@Test("扫描结果必须唯一，避免把其他 VPN 的 utun 交给 Core")
func ambiguousTunnelFileDescriptors() {
    let locator = TunnelFileDescriptorLocator { descriptor in
        [4, 7].contains(descriptor) ? "utun\(descriptor)" : nil
    }

    #expect(throws: TunnelFileDescriptorError.ambiguous([4, 7])) {
        try locator.locate(preferredFileDescriptor: nil, candidates: 0 ..< 10)
    }
}

@Test("不存在 utun 时明确失败")
func missingTunnelFileDescriptor() {
    let locator = TunnelFileDescriptorLocator { _ in nil }

    #expect(throws: TunnelFileDescriptorError.notFound) {
        try locator.locate(preferredFileDescriptor: nil, candidates: 0 ..< 10)
    }
}
