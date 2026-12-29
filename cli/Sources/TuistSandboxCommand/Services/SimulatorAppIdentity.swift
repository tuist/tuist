#if os(macOS)
    import AppKit

    /// How the simulator window shows up in the Dock, the app switcher and the menu bar. `tuist` runs it as an
    /// executable without a bundle, so macOS would show a terminal icon and the process name; the icon is the Tuist
    /// app's (`app/Resources/TuistApp/Assets.xcassets/TuistIcon`, 256 px, as WebP), and the name is set before the
    /// application starts, which is when AppKit reads it.
    enum SimulatorAppIdentity {
        static let name = "Tuist Simulator"

        @MainActor
        static func apply(to app: NSApplication) {
            if let data = Data(base64Encoded: iconWebP, options: .ignoreUnknownCharacters), let icon = NSImage(data: data) {
                app.applicationIconImage = icon
            }
        }

        /// Runs before `NSApplication.shared` exists: AppKit takes the menu bar's application name from the main
        /// bundle's info dictionary, which for a bare executable is empty and falls back to the process name.
        static func name(process: ProcessInfo = .processInfo, bundle: Bundle = .main) {
            process.processName = name
            // Through the runtime: Swift's `infoDictionary` would bridge to a copy.
            if let info = bundle.perform(NSSelectorFromString("infoDictionary"))?.takeUnretainedValue()
                as? NSMutableDictionary
            {
                info["CFBundleName"] = name
                info["CFBundleDisplayName"] = name
            }
        }

        private static let iconWebP = """
        UklGRpA0AABXRUJQVlA4WAoAAAAQAAAA/wAA/wAAQUxQSGMMAAABGQVtJCk5Rv+G7x4kRPQ/oAEAVJuGHXEA/52HwnU6OAjatk3Mn/a2H0JEZJSfhraf
        giQBbuNGIv7/aBwMSm10z9TsEzEBDiRJahvJ6WDvGGIJFy+wZNu2GknSu+9LZg7hEBlO6QnBxcnMzMzdqhFwjaWGUL3qMjMzUzI5BLg5mZvp37VM78tj
        fcn0mxURECVJqiI1AvMChwEV3bsfmAP//u//9SN6YQRCKDBcRBo7PTg2yWPF50gmGVcuWRUQYeB+6wTZBvYwR4wqJGBnpCRK3ZFrkS7k5FrouyZVLoKV
        4LjrbBCJSotxSAQrJQDG+eKqiDRiUGLvR3DzR7XFCEBpN1YSq0PZzpygSi7Wn8PDeIRZfhIYaS2uC1JSXLgtWC0PIaYcH4owYbYqBLNuAuiFNB4c1lTG
        sNBthIciAcTWBE7QIJGxuGScuEqHD1liLIfpoTBKiLUbi+stiIAAKt4XxZDGIwd1eSfPFE3uww8HB4Mh6b0ZauZcljlFICiJcbCnGaLCH+wPmc/OLizN
        rCx0jxydn3SdyanJjms0ioO93b2DYu/C+e3+xge9tY2t3b3+UPNM7R3YCBtvAapisD2cuPqTn/rYqdXl6UzGNw13Pnzi1jOzxfbuIMur4o3mWpgMN+wN
        l+964MajgUee9oZiZ735vQpNT2aMKnLsxM2PP3n36Xzr/CDPSl2j+5ERVPd784+89Cl7G6C5DY5xQaEvxz51/O67ThZrWy4XoY0TmpZpJJBsf+vEp58y
        twCoKtpg46uq4j0wf+M1nXfXXU5aFRuXy8MV505+9sGyXzjXLrt/VY4Ey59y/13vuKAtGkcD7vzMF14QKeC0lV73RgI9cnbrb7tdks2qjQ5wvrj5tRUZ
        qkprJdWhrLx2c+GdoGF1OQgdzDx8gxQOLffO7wq54eGZgaI5HSCodHD5HUq0GxVEiHrH6oHdibIRzQnTtLj6jBQqrZi0kDNXebNCmpArFtryMUGbfvk6
        tlKxamrvg3b25rplbtOjOysiDRCBatduR/wot+rhpRPszoG69xsc2Q2kldNAYAyAOrM9wUVp6XQRLCuRGg8B6N2HfbT09//+h05EUV+G4XznrXNgO4M4
        91anqPGbLGiK/P3XhW3NUF5/v1Oa1Fpk2z8vc3sfP98232KAetqManfu2wXaHCi+PVRDoa7aT//VeWnx5N3fNvK69GJkG1+W1k/drcwGsRZC9888r77d
        4fW695ygrhruwueFbV9zOlvvUOqoMML+2fvZ/sBH/+cI1PKdle7iZ6Rof7Gf6q2ZCojO6PDYk9QU/BnM6t9KsAZetx4R7xKQZfHfOyoSnS7Z4nnxKSgK
        7P+761mykWsZrF4jKcgiuvDrjIzNYGS9fadwxKeAnf3DllLI2O+cGNwvxQhJYN/714QXidgARu+nrhVIEkDlz7sFGdsQB1delgiNQGe+78WyMSv0PyFM
        BWTih+fVRwRY+qr9a8QnAuLxh393GLUmzIZdiFRA3/n1ZFGyiHmwe2VpmQrD3nc6kQ3LljOr6QBkdcarIG5WP7uUEizN+tivnUBxbEoSkqYWzO8PiCY1
        P94vZj4dBbPFQiV2ITPCdNRejogYNmbllyQpacmrCKKqlAspKSgL5q0jcjWRlmJC4v/8qtNpwXRpibiVmxek5D8B5138KOpcWopZjVobFzGZFkxFpyHq
        0gKnpo5pTpenRZw7Wl2M8wZPqDwxHU3mAsTdevrOVGLQ8RKHrnBuVKSFmcgZtxcBs25aiq6z4YxDmZSiZvFOWTEBSUG8/lta18iIMmECxlqlCaIQWCHW
        wmSiLCI6mCKC8VRJqw0TxxZIkAmSz4gAsR/MyRZTJG0EEm6AmDqmScWY5xIj33LI0hl9ILDw2C8rOsnjCCayXg8J2XxDymzk1cTzUX4JUyeZVRIs/YCM
        PiaVs1hvgRKibBk1w8yQJBbNim1LNqZJT2tEgaz9vAUlsJ5MiH5ZyTCsYmwI+5NHMxnqQ36wNmlkTWncu47edBKyqWTNAIIkMWn2knElSwlQgEqSegQe
        w9a5A/uxeZjg65heIIHyrTXnL4FzByZjGFKgqhv+F9W+o9tDwqwYp94xrH0HuoegS6wNKEOosqSHaDiSdjHCVYZ0yITqh/S2Jwb2v1ujQSV1QMlVCVpE
        sQ6gDajdGX300Tt3AJYg5UmKJOnlDXwHIfqwT4LEVglZBOkBGpFhxQBQQa25nBpRdjmQCNBzRxvQwM8d2A/BYUJhP3fAlVVdSqm8rTw4maDrDYxapLr7
        lMW7Fm3SZwiSoH1nDRdoqhgk/1MaI25SUlSwLJL9YEJ8B5koAox6g0qTcbS/O2DCrchAnvy/OxAmKDOeQan0RVpQeAgRz4QjFAdpQb+wOkZcpgd7KRFR
        9g8gjNXMeqqDvbQUewONvorSA8R+QKEYpIUZFvEf0UxMsyHDcEbqlRSfGsYbW0YqjHv+YlpwcQQho7L+QlrEF3x4UcXz1O+mpdj1oTgiuZ8Q1BNEYkOQ
        DkA2YO+m8WSkrqcF61qaRfa1lxb0wMi1eLcxRDIaEsN1R2HUNqTbTErD3XPOM+pEUahba5KOQta2lCKMZgOoat5/5DKfCDX8ZY/s5woAsfws4bK9W497
        TQPUH79lP3OqEESCIV3/9PVMBXj96X5mCsQrRvBzDyEVwENzhSo0JlC6WTyWjI0HHiucqsYsjCDfuX0iDYbwE3fsGEuJBkvmu6euSoOh+itP7WalPqaJ
        URTd25EG4PbOiAmpiGpkvTvTsPMm7uplUKg5Yiokv3h8tkiAAsXs8Ys5wr6iKtzQXysJYFWu9UOt0MVUquRr10gCWMo1a7mEfGx2K19g61fKhVH4bM8x
        IdCynXv/WrQ/cO37TiDmiMob83zDTbX91gt+ym10pAZ9wGWvn2l7VnnmdWdXUewaZWK+2Vto9wp+obeZM7iOarlpd/7+srQ75OV/lDITu7hA4KTbu/Hj
        RYsfKD5+476ytimDUHy3eNC1NwlxDwy7noLodZWXJI/c2ubMrUfIuhcN3WDleFtXkOMrAxfKEN/roIYbXnmUaOXMo1cOHUgKa4GIcZeA+qVOK79+sLPk
        oRroWJOhcAQIZ9u5mCUEIEtJfXGjwKS8fW0gHUgJ26K+TAmcHwha1YqQgdj9FlljvGArO229vrBFs/S3BGKK+kcQOo71c21anFtHVeQETXmFe/d1Ud+G
        8Cqvv+uqbjesvQpGQOYf/KYAW68RieI3H+RkeM00Ik727sUi3/nRX8T5ViPonfzlRzu5JxtjKwB0xKkqNC/OdT4xrV7QVv0w07Wv/Pny05s+s88LEM04
        xKhQEtsf6KlpFQ+0kL06rH31W0snpy5kAojNbIZMQgKS6bk3dhYWoeKlRbolqaryt6/9fOnqU+cLBzFbzoBuAlkSQRLJ9dy//rc3PweFeBIY6+44shVR
        BeStH399Z0T19l0Z7zKzOVtFk4MzCYR5vvvf3//lPU5PQlVEfDl6hB6OQaiF9gSAqB3n+X/++hcXVi4/Nd/rK0qpGT+atFMOqGAGSO263n9//eOf/umd
        7ZXFqWyc/51id/2D//37Xxfml1dPLA97hSuDHUaozI06Kpqam5zXTtdfeP13Pzgye3RxemGhOzk3N+ny7uREJ6sYMYSwjDSe9NUQh/UwpsaKJMEVyCdu
        C0tCufjiYH+vPyj2Lm7t9jc2tjfO96ZXllePr04e7A7MT2vGokQD3+PEjEhsqEYGhfeadzveFwVHjHkyuyzPM72k+138eAvzgouo8JB+OBgMC0/vvUAl
        U53LZdA/KFRtqJUwBo18k604wQg0aWRb2OcRzFqx/lR5yktzv8P1gif4PaQcvR05CwpEg6A0VlrRFoGghJSj9h6QsLRczaMuDBgKxXBhaeIQ2B1KNdeA
        YJg8BRUScHyaVQnCiQrONgbjhiAct8goBzCCilGDxjuIiYrtAoJnISTDSK4HI/lGEizdgRg0fhkPpUIelAjGonbgY5FgxmsbQSCGqxw17Oq8lMvJhtym
        2B3HjsgfwQ5h7YwPHFFUsUMvnRizTZ+QxrYiB6AJAgWscESyvSRb78Yl48A1jjR2wRZWjTi0o2kH6+S4fdcMIsCwv2pUdHepzw+xdxWyikN1TzSzZv0d
        R0H1lI/NzDNcohLQBMf9G/fhqwa8hGhsiB0nrWPP3TgS7gNc4CHdVjjQKp/7xUTVxAI8LKQBFGASWEkwblwmJ67kFDsL1i/r5P+TTAIAVlA4IAYoAACQ
        hACdASoAAQABPjEYiUMiIaESar4IIAMEsTcUXLM/7Ba2Vkg9sR3nkCAOQQEBau/JWr2S/bP638tPbgtX+W/CP5WfMvvf7H+kD4bOYv9h9tf0S/4H+39n
        39p9QL9WP9d/d/8B7avqy8wn9C/wP+9/yPvLf7H/Zf5D3Y/2L/Tf6T3AP57/ePv/+b3/wex/+8HsC/zT+7+l//7v8x8If7Vf+j/Wfv/9Cf85/u3/e/P/
        5AP/p6gHoAcCvo9+UHor5rfS/tP/ePnE++v7nzWdbeKr7Jfc/7V+3H9+/d776/1Xg3wAvxf+a/6L8tfy75QS2voI+8H1//Wf4f94f7n5VXoj9jP799tn
        2AfyL+cf4n+4/tt/d///73f9w8sb6n/1f9J7gX8w/pv98/zH7h/3f///OD/d/4f/J/tj7p/0X+6f8D/B/479hvsO/l/9G/zn96/zX/i/v3///9X3BevT
        9if/l7m/6n/9tpqHW+Rvkb5G+RvNWM8VdMLCgTgcdWRac9TkSiY8yCSMsk2Mts9E9ZGbEAA8eKQE6QgpjY/K3x/4nT2sQ/R5Ly56tMRXaNT+SkFKHSLu
        Zct2omPTIHQaOznPUrSvr/cZxaorn9+AWgTSV8Cgp4kg7nAucV/zjSISMtnb8nL9eD9KdzB79l/i+cHVSEA20LVYl5ihEu8NQJoCJS7oqASTLKCGA/z+
        8eg9x894DoygX3LNdamccLiPd3v2IZzyUkE3tdQ+baN8m83//A+qMzpuxvTjrRorK+rcHB84anM/AIh8FWrL07JmBNAWd6aEgPztTo7eF3u+99SWz30C
        4w2xqbk+BXFfRH8/arB9aC9r8pUm3sNfP5D9UZVSqkmivAWKKuJ8MxI8jXECxXRCJcXugW3bHXBRhyaJl9P7VKVMZOHWNHidlrFaf5kOWez/BjG3sHuT
        y4xUS7cJuIg/tgfH0+T2CcQHbAK0jRK/8z4giy6JlFAN80zP0AdqbSa/lJKzAlngKJkCv56CWy4DTIiQuLmizTibgffDFL8H+Eb5Hb7vnVnQZNlHeT3H
        spMNyNyF4NXfOQ2lT0BLezui3/+IkBDV8mOyDKjm9my/lLBFDGBrbZTgsqsmoV2fhBgDJnhmRNZ5XbJZdbzYIQVJxIYdawrLzlmmxh3IJIQRsFg81YLh
        ZRr9mWAnLZHOn9UnFdv+ldcpd+o54cG07QswM/ytMMOQ9Ykvncz5qjCaCYva5uQI2Ea2DOcTiHgEHAczvZPwc2ln+mmkkbgVi8tKSIyEkzIxwMQVsfcm
        TmxFkJpb9EP3KcGja6SmCFP1LSurZOp5WRIAsY3LQPnAcT0QCiApTdQVqa15CT7yqJko2/65Mwj73WbbqmQG8IFh7388VPt/cFYtGznVDYEESNXUR80N
        a001Xxda3BD3OSmk5FewFE0Ot8jfI3AAAP72kaAAAAAAACRV81dMYwDQzhkh3rYm3EXDsAN7Va1FfQ3nYqxPUYdZ62wpu/KChP6bFdo+brAtUEiE78Kg
        bmDUlcs7ZSDihD2suZfCOBaZKKsRyfxxMOMQS0Hn0iugudUZMXLN1GjbbzTcf0vK8Kb7H/eVUgG10jlizmZkFXNGg/4wt4qEq81Cxug58NwmC7tzarlo
        PxPsPbt10HABf+PDVQUCF0tB4hHi0PrAPlyYbgSot2tDVYRJ9iV/wpk/e2G4Mwv6EcQ6rzdbPjCv6YSTVbYadln6cwNClF5AUFtxc1lLqGh4ZLZTpsTe
        5DTawbKBKi+raV6AwiyEB6kmxmthGz/ovTg76nyiWBmX6UIfwq8qU9eMhiwspiuQyiQwRLQ7AgauvZwlmzUWlnVUligqPyWe2tIAqKcqVFW5yRtxTbry
        H3idNwXf48D6hbTnLY7nAJfI6hq93jZJrfiEx4D2SWPkCKANdguhfwUSfajlSOHfLgDothnVbnL2PyoNsG+EVHueVaqh7ck+FON21Psq/Eh8p8vw3LfV
        71cP9CgP5E2BS2C/6nyvzZH5BMPqR9GJVcnYIZmh7SEw1E2zxixub9eX110NGWm27QASEyb1RBrMB43vwpgfNYy1Q/6SfQndDVSY95pJN6i6o/klwWF6
        9kOqmf82kpafYJp2Jz+chd7OyD05vKnS3KJaxgLNYlN1sINplrEGB8wjNy3FEY70GFvU3JrnaeQxeHLEx7sgR1apOCVzB8vRVzNpaQSPMkF5cmD6E5LT
        MDorzZvfrzrHHUdhxKsgPj+um0kfNoWRtnTA9yAGkHRhoYBX2nkViZWwCwwCFZVa87BiQ0PD5nhDqvrN+AyOrJY9dxaeul/G/2k6KHv3I/5+EufmuUXL
        4NiPfc+u6qP+ILLYJqliehjA8tyqewe+X1Tf04keAhI0RWLdgJiK6xS0/kCnseCaAhBpfoFhhhXx3xh+kjU/hdzCb1bM75BH/wZe0joKsdufcQoWpSTY
        HY0/9FljySVIj57PNA4ZZ7FIoX54ZJTXBfxoZ+AOwN6BL+J+1iFksuMqz82zBupbFhwR7jB084odtlMkfTwgbK/7K3PMN0OPwiICeqjLJNIA5CjmmfP4
        U7pX9qGRg3kDTbToZUbQ1X9zQ3zzhtqmzig2CtQB9Nry7PNZWlpcGPWznJeTBsi/mzbjxobPLIhqqBwu4oVseKFbkD6Ni/ndDHwSQB5VNWrmiqsSfvGv
        fa+95I5ekb6pM6Qc5OITsp6SiOioTB2jucZPpudODGH+mNKwqua7mbQCzGIgPHDMyNH0s4WRbyA/X+VPY9nGVd58dyTIbO/CqsEjS3fk/Q2l1MFzvpP1
        fdHi+k/HQ70YhJV/txKLGrEimjJtXTFeAmaPvqL9zk7bpEn2YxhAsq78ZHQW5dLU1DbGtH5W2lzdWI4xy0wt1CA00dlQ4b2FGV0/3WuGjGsYpavNqvKt
        o/7nv2XGcMw9GJ55QCp18LjXkVFAZKPv/tIwK0FiLC/0ZU+EROtX67vCMXyWFr2C04iGUdLwZpdeMd2e20bXYY7r+rEhf+rucP4zcY2q+/cTf05Uc2l0
        xCDEAvz9h6w5FAdu5e5kWg/W8tHJzzg5uz7ae5f6ojxZO5u3JgV4v2OwdEECLa/UVPMGGLSbvKhnVYPn4qhuuWIlpP2hj6YuaJ/wWxvDN65VjaUFL5R7
        /AY2GZqyVZNM37Vjamh/QSI5a2ytulnU6egY6W6oNqzxNW/m2GZr9fupJxDaFmD3BsPqlHuOY5EuDu56tpgck8hY3P0anAu7a/LMyJIV4SpnSmcTmxXa
        tT2gkxhLMNO/EnnxRjpBRrfpXG7Oux63SjUCB6cLRqIMojxB6mkckuLa8qU4FCL1dellt29bEU59SFkPevsahVkpsg54b+0iYtj/pXHkScHM4sZQ/KmX
        XSiPCuVuusGpbVjVs/LpSlpvoZXU9U6C0NxzxRVlyANB67xGb0w3OV0UyzHIYMSUAqO8nbeJvwBXs6qT1WQB1oI9bGJ18cxgQU7JBo5bT30CYMWGy41S
        //n9VR/XyX2r786FKsUnHCKY0qjieA2EEJj2i3yY1EI3mh7o2GkafzL9YSngn8WQ06Xuknf60wgOGrIAyGmE+mjEo6mO+O3RGRw8WbNEhjs3O+A8WiPb
        +hAy7lq6bSbqPcm+AcCArDkUpOlAYa9x9QxF2WVeh7WcWCKVevxrwRvp30jOaD2V6VpCaKMsZoGk/T17HYX4+V+DOw1YiAnXQVOMvaFLb5WGr8uEBavW
        G+eiID5atOxBiyZLrtRiObg1LhhfBTm3c3coYTYMi4eG1JFf0EeAWRWjpEBnNlRSj/dcRxMxloo80o2xvmNtoFiFdejRbP6uUJMG18iNhENvwVBIiQTt
        GdnnH8AwliMhlqMfpaichidAT9GNFhG1Sf8R6clFvbxpJdAku2OXs+sl4XR4bBMNQZRWjSgVnEMWlyb7OxE5QmT6VbNiMUYd8d9vCQaPhxLRBHoiCOXj
        HTd4IpP2mcRM8enLLUj+b4lT55UVEyIasLookTzJNQUyYxqWsyy0zlZoSzUykCz23rCREINonFdN5QjTfNe2yhjEDLGO1WPd4j8ItQxP/gMMZgchbgdI
        n+NcPYtTw87zWfhJy2tbdPaVLCZKNaRfJiyl/cbFv5NqoeKS4UZb2KD12+Tb80GDb6OVCsXP+weu1DANSj+KAANTSEdKX/GOJee0AY9ir+pFn50bsW3R
        eIXjzPO6iXs81HgldeWODZ44gbB7yAhezjuGh5UmVQHrHfeoQSuqwdafAqO68Eid1sawMZUIlHsMFEedvwfj/mZL9nlsBmCXv34JFkLtBEvj83MVVmGC
        YAmGleNKu/+0AkzB2dS1cnzaBLoB/WtWnnN60RoJO/OKfhVAIpeILZ85hWqX3zUxoKz3m9LyKdcF1KE6xlCB3/ywqlC36nqTcTepzJ8QqLF3hw6bCg6B
        vMLOQ/kK8C60jEQiS3sY44zaZY+8SOFu+cOnCuYy3+fIJvaRLQGYRB58LPyCwBnTsCFpRU5UCx1CwjjX3JWU72U1zHEiZaIhxhwiQpLmbA+363Exqns4
        z4nIHWvtObifDOrg3oSLOdBNj177IFzuaBIyKpc0zFHSCnGAbhlPJrcLjOS2ALlnV0rEm7anGr1rEBcwAsl1kKpPd9Fg5xy4ppm4gJrBLEOaPOiRKxvc
        DkvW2QBrfAwxhvzTBf02fHFshhSoHHKlzhsu3hhNLcGyU8Dp5NbUcLpAWPQww7NJVa658OsZk1M5heTIAVIZ4QKTbUchVKuGPnP30AB+/JCwSPRlbgz8
        9lOHeY+JPFyDblDKFgquy+uMzqu0v8OaNmD7uII8v/iTHqgq6y5pUOEqkRPzMndNuV/mqaaawnX6q6AcI5xAwy7GK50yIYvnI+ubwp8/r7x993lETgm9
        lhfnl4qYuzNIHETAGhBIivytDjgNkC1F9GyuMVGUs9nvBCL/oYcLXjRBjlWwgCR63T1yGSKa4PjYu2jcFtrCUo+VdccsQYbqbczk0pIBUaoZz6o+epK+
        y/xsirJsGMSCmhyDOu8sQpqLnglwBGisXgytp8/RyMPMPv+KMS/m3eOsPiSO4SLKf+CZHKWYPSd6TQ0Iw7x7iFqt0DPCdb70aoO+Fhf6hNFrJcewVLaB
        ecLyafoBw6HFeOtEy5DIrnzR3VdDapawkPp5jl2sKLpFXDJRqXudwJdkkfWGY/x8pchFiJtqOpIb72bGM0AQcFDv5y6d8w2QnysC6tOTpvQQ3M+KjY3v
        F2535b921P8PFVtcy2boWreqX46vkOcRVy+/+Lpyj4stCzd6JPLkm4Zjc2cn9kTdRXckaqN41pBauwosBLGDo8dq22qdWWLu+xPCjeMFweqfdE2GM5IX
        lt107DCThHV6UJGHOgrLaLeh0OaoXCWQ79cnJ4gN1w5MwlO5e11XGKIOS1tbgVzVhv2QyeK+pnyYm35/F4mX8K+ZB06uG/DhYDvvg37hwJQOD505sEQQ
        5RvcfFzHZDY1+oDfHc6y5AvYymtgl04P8T2ZJ0bFGUTAhC0InKnAj2OohNAYfyJuCGYMtovW7iENv1+10RbtsOdC7bPZTy20baHsJWRkPKQ3Ea9StSAL
        jcjXfjmL2J+IDngeYdp+ksvPY378jdPtyWsD2FVTH0p38ONCNeIzoSydftDSXVppghkSCgc7siKAoTNWEmB2tzFvqIcnpcfWrB0/kTsQsWSwgXdtK5Jp
        xY1eDu3xmYfd2tkhfi0gfk9J+O+x6q9AzUIDbxnwudAuN4UdAbTE/XKCL6+9sA+hN4h++QPZ16hcmERRYHJ2h9QjtAQd9DlhYuILe3SVOYcBDylLPk08
        7J0o0Slg0J7hbGosd2q19dF4/gNhgY1L/WKqk1LFOtfxaEp5t7cJzZRUt9b14CvU8DkF/XD3rqumzuhyIO+Sfp19Jc+c3yfyvABTcdiGNIm9oeSelX5M
        NRKVHLSJMyy2OLAJQtYVTCEkR22Wama5O5HrWoHcsxC0PKT4nJ82TBBqrL1izN6YiJ7JlY4fjCiVV13oMh7J/aPbfkLeh2K7zS5ajWwm8AtNYgCGS4HT
        iaTtDH5BIVLP04M391oY9j+VVMcoCnjZAJbfS1zt5QmPYpC1JSgPubQrraGUyOt0y0z75cByamLE2L5D498j4WGHb7fyajVM/h29owJztKVWLXyGnW+8
        SYwZyR31f1tC9VQvqmFzfeVmUQtRZoEmlI36PyWywpdzNb7wPlW0xZ2Qk6iNmhUdRDppUeewXnxBJTxHXhhvHgDVM5OFiiF6JSQoJLdWimMhxY8vKqrL
        0rD/FRQMiDsb/Qxy/FaFRzLhgdZwNALu9l3YAj85NP81be/erks5Q8HIRIenqdys4cRrJWpv+Y35PZQsvjMMPKHlD0YOLUCyGMyuvfkJedjzn+aGAR5b
        iIb4/iE5IkSznmX7uenUr1HgjrCKxOlSYQ7lYkBbBipK7AmO24BLgcRCOtMum5SrKMi+UlTLVRdUiGHKM+PdWb30+Nh6pgJVjXHt3+jLnyF0oIEKt+Fe
        j1CwMbblgap0fB/XER6ld2mLb0R2Ws2wCcTfC1FzGqucewMsUM8Q9fyEku707filNqh8CSvMoJdCOBSvN3+Ivkm643EpE9g7T7UWbdRVdbXB2V33d6M+
        c3nUBsYoKbBnqEsO/vxDVB8qpx/3gVK7eKEFtPyDXV+yrvrNIPqsjdWds6Fc0/PTrIRO4vyro16SLVMZO+eI8TUMi08mcDpCzDcDtU3mlRrBjzH/gYXc
        m/tpLjBtqwWcoQ1ermzrDNPQxU8fbjKFGuE1dGdXInnNVq9k/X7TfEXSzroDnmiHwfUCVsHH9Lemnu3rru/lRkwpIppTXd3B6g/3k6hT4bflyZitcaI8
        LGhSMotsEYMhXAbYGE3udmo+0piaEkp1RDfTR3RCeEGWKrtVAhYArZZhO5KVFaxJ4mxTYqlfSHdY/tlGbC6/qDYDCR/bqLurowf4gZ9PYPvdUrajVaYf
        /h75eXAccqVzLmcBQ+hUE2gEovKy5AS/IYh8XlVtaHqjknoiP5K9fiYPfiXTRMPEartaCuvf6T7L+lxyByeWzmZfqpKyVi55doCi7BshbaSPP6uT/Cep
        zij4jyO0wU6Vf5DBBz7C3K7XcIn2okAeOAuWMY3vZzR1/8cDFOl07MvXnIA8zLn/cH4zm48+i9id6aDeQG1u8Lcq86GWHRl8DP/tg1xTe2nhi65riaxX
        EZUWzK20/8IxzAqA4BAjLLucU1rr8WYj+Orrs4LJCjo3CgQsbuOdW9Dr6VM5nTHuB5rpulYNo+rqENtuC3rgqulVCwGDLSOplCz2LsiTClQiZ0LdZfVj
        0EglEdglfFBx5Ogmq5dhUkYanljQ2/cwMQJlQmqtYWVg/n6++hgtZnCegwdtCNfOBcP1yZbYGOLw77EDAAU9IpfqRW0Pfw75xQb2ZBmPfThWV6bgj0qF
        ZhDBjOqvIJCIxAKtKIGY9Of2robYI5Qcr4xRTYNMP9dmy1v2/6z/CQQi02DikhSwj2yS4qT3dmbbG5NiaVlPGNA0hGPf/IKsNiELPLDMTrqa7T6YX27v
        6fy6aqveu8DNB952uJMxVgoWSIifBlBCEZyZFeidyT8w3m7TdHbRYG8TytoIk5+Tv1w6+NIa9ezxs73R1wf/50EsIOK9lcWobTLONPX5/k3KbOMRKJtj
        r3TCXgwQYuik4RAeJ9ZDvVuS4Op1g4ku+R44Ohn6h/M0mZc6SvmZ9dnLptNkLAGbeVWzRwyv2Y7bLmhKFmsY5qXITp9GbaPDhy0PMpnIwSCdVHnAGpT3
        4D0fBsho2t7nKQNhyKMKc8juIHvwOvfBhigBxJBzVLKFNnNlsRNRYSfa/4pyIAq+gUv+PZZ4WNKN8cFmVOcCicZPfvRphXdOfjNPNcjkrwNv9woJvsDp
        V5vj/sPjga5uQqevRyg5GXZq2H1hAB0MvxNMOSjq4gTfLAIw6awTPjrL9+NnIeSaBIwNyuweuaQWaTOWI1n/a4dmDD9q2ErAAHsDQvGIl6zfdJpYt7Vi
        mLSdr2rzxeXqU/Lj+rnfbo2+bayzVm5NAEUFl7KpaGCWmc/pOCNNJscjitCydj0u3EJBhqpVgvAE4ePmXv8rWCqsQwJjTp4MRPdifcIz9KBZLiTLnTSF
        ks7bzPhFlnvosZg4qDgKbtgnAjW8DQPC1GloAiSqDhqPRZpvYjc9IyOVaERj4MA9gPu+v99eyRBfjz9lcF54rAYEU2fmJ1WrTAx9HlIloCFQ2OsW4/86
        d0MtE4UGJrKqa0Ovh32nOPk02j6dif1Yz2Ajrizm4iCOD++uLVSjAnVvWzTgciEsP5MLvG56c9/bpNrIiUHtnPOCD69N+3w4lXKR25q5e6zZxYR29Akz
        cs+85tDt6XS5055cHPnuTSJhgJZktr5Z+AWIktbt10tEkxeD6uvI/ODoYn1yLStMo11vXH6qYvSP4fvK5/q5HTXIXwBzVwbw8jgolJlxqiYn13Kkb7B4
        alKQ2xf7lIahGTvSoiOinw+QUrKDQaUkvUCky8AMmbvipvNmaL4QhEJcYRrueEas3oVxf/NEqSCkHU6e19Oe00o6Cy7BfYAw8KnC+Ker6XUIj5rSpL9r
        bhSxNO/8fau56fwUjfPwu5j/htN5IwzJidWKJx0SgeSpVcQdpn1IkImW1fReWEBV5mXAVQCZVrBlI2fFJ/Szj5d0n2wePyddyS5KVWG1qDBjDlCL9721
        5xlY9aStokPd/nQ5NFULs5e47zcpyithHpbwCl9EU62KlNkR0+yWn7fqoZbmn5igyhWeynlnsAEkhZzfFFBdctP8XmnCuJAn9wf+XgtOefR1jqbW9T3K
        Fk1GzOnf3SD5azxXNU3Et/8HLnL+BhPYmWcy0lFChBbegmuR7RLFlewIAY9cZ1eYuxOa7Tvk2BJhDX70woFOiNqsqYqxPB19+01I2SexH4/JDzE2bqpS
        7lf/M8Z45dGOM3Wl8rvuB1V5rT+yfcbkrtH3ZtGLqhK21zSK5efshPnf5+yrYDhyyG+XrUt2c7Pl1IN4xwdbqUUCnN+ou9ZZEOMKcEa7sjUCFsizKkpP
        iHdno+EiOdV5H1FucZh/MNrhZ0uI3JLqOOBBbsYg8OdjElEZQYYfaS12ib6Ty/rvrq2mOW/3I67QYjvukyoGJKHJ/6eo/McB+rMLUfip5jFyFKl8cEVn
        GRxjDllozp9rsGvSGdrePKU2/LFdpEOw5KYquf20ceb8N2mjYa7wT0Eid4K5Ndzpp3HxnXZoJDuIxcBNflrWduf8z7k4ne15Z0r4Lo+6/kmzpL7KKG4j
        8RX9QXd9jbhN2i2QGjqAgt9BTD9fcHU/e6fLLLNCt8BC2Bs02da7MN9PGv1i6fNRuS2NjPt4rztk6eO6dcJdNOuvcoJuRqzu1l2ntVLGBRE04IoZ5M8O
        SAFc3BOEYVS66+KanodKnCkOIuVtp6+du7VF+qs30/6EkYAyrwhpD0x3pTkmbbWmDMoLSZV4XZlJvmsWUvViFjeruHf1noZWtSqZl2GJfA+NhfJw3HXs
        nFUUE2rUhbC+Kg2cfIIFkXu3XaG7Lyjvr5ezcxieU84zMmACOJcAeDZ+gS9nxlhsTxcd+/Y3/3v8JJLCJBkvFRBaTPMs+7fnyuPNsKhCPInQOQBlt1s3
        4tQR/pXc3C3GrbplSoQYN0YAAwXbQrUkvuBW5GPMwONOk3p9YyyG9sJ0Biu8ohx2DbQf07zEwK7VN0qWnJon3jtoqlH0hHUSvJ0JwDhb/iY0agmPuZiP
        FhoeEiJ9TN0nnh9/8KT5f1fkLqAI0xocKpnLOyztVcTk3QV/s5a59v7puNv/06ZJZ21Yoki5SEbNJS8z/9bIkSjwqz66mNTbg+M08EoPY0UxIFJNH/2+
        OyuYz21U/Jr/zd5rDU7rukI5W99Wb9udCnzCNpIMP+sskWOJ0Z93En/evYvuMRp8hRoSAyAVlcso46x9PjkROeAtF2FkU7VF5x47QKkJ+8ox/Rcd6n82
        89CgttKnPhPi3D1T0vZzHF0MPjPI4WwNfTfyqtsqj6XzbL0Em83lMP/x3u53s5J3NU7/x7uKzchk2VrZErrLUY8yYA6AHdmCTVmuVNPgQyo3bNtq9N6/
        Eg8Q98meP6d8MlhLzRaN0pw/CVNTUcC7nZv27LzIPJuFxqLjoFgnxr+snaFcwQI0uFfSlBHg432Xgjh5oddNqyu9QkRlbC6eEjAX5PPldVAyrWwoLyJC
        /uDkEeHpAPf1YJHO4tdxW0Q9b334DHrlv4/FbmIBJEYScXt6S/EhY7rsG/kh8sB5KBSVEQ6asgDUQVSIs8+THnxWjtlsBoBBD4/XBsoSdkF/pVIWb9+y
        8VhhnH+J/vQh5V8AYkqkXW+6NKaDbwpVkXwSK4QexoPH/eSg5pq6pHZVEop2AdSEfAqySCAZxS1TmgYRz7XH5Vu8/LPBJEmeDGiM3rWldcHFXUUzz/6A
        koF8eGgBJ83qAUK7qUjJDISyY5/zCaMlw6rq83SMTcEeDyAlP8UMkktOSuzWhNFh4+Z7oeVKd+IgRpBQwS3WU9MWrrqRwPT5yt9a6wO8Hc8gXya1CVov
        8CAqBq5nn3dmMEMozJgDsIe1kwiQjmOxOlyW6ysmjf0iEdoG26VELSEFhchzb/ZiNskXIkUElx4Hrc7E57XnkC6bGVfRRwZRGEbBUc0YWIdLdtXbuuks
        UT8GHamK0dtBmtYjFzWHJqEdo6Bg0/5JZYogcPTL3LXf+IC8OtEL1CYkTwhhFyihTHXhyRDjMsAdxKzEUB4cx4hxIUREfFr2lO2EpklZOMV0Fe38Dt4G
        q8BeG/QxaBF/PrYpz9ZSuUczFAcu4FOrVBbSaVs4siDvkX0OqfMWWfDclJoeAYwc358ZRdnF2n3mHVm2O0DbSau4CV8Dug0nGyRXUPVIuBZ3b7VCd6Ni
        bNSOeK15ZAr0geGIRlNnP8h4tSwcWVXcUAKI2602SmfaAlb/tnZmulEjJsUnvXoV3s5xmLFB7Tb4h7Cz7nHWtAAD49PzNHZDmvUnaqCytBsDaRdxUebb
        ok/FjFqu5p/dpJN2WCLz5B1j+EK3OkOiOxCJZ2R28B3rP+rfRPLu936qMDFpKy5IuVXrhYp2WSrkUae1JkXgl310+tI0N3k46PoX+BybI3WxfbRSVior
        yV60sBbxN7boMOjylwSfo979T3hhoJPe+Jo6aeEgMzzVFe254p9SC8yrDpTaYdkVHPxi0Xv0HKJWDtVR55p/n3bG4Sm7gYmJw4kXVA8WdhJ7ue23C+lr
        +Urm0IPDWk5MOO9WiQzO2YD2cbqwaCUpZco1io8boTjvXqwGb8R6DhuGCfAfvDqkFPHAgy2oIuO5/JwTdbXkQq83TqZ6B42DBDYcHzOpfbb+57b58Oun
        p75TKfRnDqfu72s62yHrAPbSp2AdKiPwTSjw27t5wtpUd9A60tmoDQm5c/5twSqqUJB+5N7FqxHwaAckHj7cFcPEVeEhDNs30MHUObUFSy7+2SKZpva/
        vNbA55JO8LEGmmDcGL72MskffjYNdRX6zRKnsGYCqp5HNVmfI0V8WzujxIDXEvHx0a13kFv/s8dMVi9vQBDbyv0H95kzMMm27MU/45obr19cEqQSZkqy
        sFyQfasf/fsyeWJGYFXSgNeBAy7G9jd7AQHfLNUMoLSsgLk1NJWRzpwDlxsZwiqpDi5/uSVwWyZ0+Smms46WHvHjwfcBdRmvDFmMI6uYCxZXcCOa6Dfj
        q7H42EN7Rq0KQuEiCeQKsHIOe7HalDP14IsMuzMsASAArdRTH/CelI3efDytGPk3hIFJ/ZoYWcMLBYfgDNI5b6VZ3S42f4D9SnujwyruzAw+z2jBvQM0
        v6e2KeN1BTo5SMkN6sP1XM1H5cmnB10cemi3Gz9wDzcRHP7WhAwJrSO8wc/nHy+ZqapuEXBQk+VUE0egapdfLoS7jTI1WzmLdOgJ0J7omppsEjmbZm1K
        okBRS5hWXA4P5Ufy28mVAWW7EU7BAOjB2h3C38Mjtjnp6l7EaQ5PPQFIuMMZUxDxR/df9mzlSV0mR19EesSa+wNemSCwwPI0553LPjIrz7Pf3sebCLZy
        iWz6f5OXwrelNNkxRfw836OsBpaeTLBfCVI0Pb7ds2KiNaWgk70mauSqtU2wrh+XJroOJz0zQGGCMDGRxQr9G3QrQaXLV0gFz6pDpJpWbR4Lu2EHFgU7
        U/QnWm75XvRn7cKgyrH9qN55q/lW//jZ3782mntX3ikDuPqlI3gxtB/5far8EomQdBiz2Cfv9FHm4RqaRY14ayamcA6zpdIfSLOLTQdHP7EmXZ5vunRc
        xcRWQBGEdx8ZzjUjFbjv70CR/NB09FsGosjvc1WUNI0odRpK4EXBUmtjC4/IRjhTeuHl1zbcXKGUp5tDDLMr9QySQBX/6gU0qvFU/pCre7zEeU4soEz0
        SV/fddcgfXyoyNfRzB7vb13x+7yZm+ctelIRhfAatLTMlMlF8tSF+Vu0gBmSLNS1icflHlPcSprg/h1ue6y1+13kSjI7VsPkGE8I5bftpu4y/O9/o5X2
        dQWjfrpIDdgnVq8Z05pi1zyHQ7vawFsXb14XJrUfMdjTmFd9S4RD0XwdKWxi8LkEOFAVovFbPHcHnSsxVEXIZUHlmVIv2MbTfp4JH0JCRHmQDjmfmqr4
        Xgao0xbKhv4FGlF2QtX4jSMaFlwBfjJ3HyEDCTRLqJYIfaQiOWGXbe4jpIXGmTLkJ+sDq9Efcfw4Mg920n5EBwZYuY5rnCF7ZQsK2x4bDpTEDkIAJ+n2
        nfvQ9fWREHqhSuyOLYSurFECAh2uOCtAHEZL0SG6TRzMTco5S8aSeXKbh7y7ZPk65PMp44SrlZjHlIDN8etGxD0y63NE/CxRsw/q7OzTz3qjnpOOYxVb
        Q0nRN0ki5GHLBW4KQE4kXfNyrCS4Zfzqpe2cA90wtOdfsl2FB48Twfh8UlFYS8kBKD89nOVjy6N9uys4DFqpbn6ftgnRA1jVDLaaiOz0gw1ShruL3pAF
        tXdsUkJC14BomMgT5MJN8Aa9RrzZ0hMlRf+x7kiUfNS9KCfCDdUCBrWjernghH/yGGm1RdG0QhaU6k8hViIhyh2axG1ZPPLrYdPqylbyc8SC8XxhBKva
        Fm3x5pT0TS9tMpg/PeWcXVBoTDlv2iFwImOQYn2QQEfRi0XpT6Mr7a8eq6tKcoe+X3n8ycViL7w54eEgBHT/j5GkQc+NCAYruJQZiJttaE+25GqfVVRf
        9fq0MRCaIEg2+gbjArR8zHRwCcfwI67YKib3B95Cb/MyghL8/yisiLP3ZbEUBVH2FMe18o3Vh1vbtUKbmQVZSfg+mlpHdqJWSgAcG9Yyt4BS72l/D/nI
        ph+Trc7/Nr71zNZEp2edpxy2kY7oIPdJxfoWwa2RwUyEuH72GYFlPIcVumrImmZceLboOiqYeVE6aehtRinrcEe6LmJhAb4k3CEPQodPuN9+vds71mjW
        1GJ3xYDlWdmcLf3uDoYwsQId6ZsoeG3NdxH0X61jXNCNs2mfG1AAXbtr/g+KKSJtIduI0ipg2F2OT/jsfRiKoZ46nK4JzS104qIPkIcJfo1TSYwOoE7t
        Z1wReFC5pueFDuFcsyTpuDBfVr/Bsx0lHu5HwGiZv5QhHzY+MuC0p+hFWJAJSBMEIeVhHtb+nocAAAAAAAAAAAAA
        """
    }
#endif
