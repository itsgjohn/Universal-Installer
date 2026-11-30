// Reference outputs from the Go libraries the Zig port replaces.
//
// Kept as a record of how testdata/golden/{style,spring,fuzzy,colors}.txt were
// made (stage 1, while Go was installed). It was run from a copy of
// installer-tui's go.mod/go.sum: go run . x <golden dir>
// Go is removed at the end of the rewrite, so it is not expected to run again.
package main

import (
	"fmt"
	"image/color"
	"os"
	"strings"

	"charm.land/lipgloss/v2"
	"github.com/charmbracelet/colorprofile"
	"github.com/charmbracelet/harmonica"
	"github.com/charmbracelet/x/ansi"
	"github.com/sahilm/fuzzy"
)

var out *os.File

func rec(name, s string) { fmt.Fprintf(out, "=== %s %d\n%s\n", name, len(s), s) }

var (
	cBg    = lipgloss.Color("#060607")
	cText  = lipgloss.Color("#eae2d5")
	cSub   = lipgloss.Color("#8c857a")
	cDim   = lipgloss.Color("#3a3630")
	cBrand = lipgloss.Color("#c75d2b")
	cGreen = lipgloss.Color("#88a57d")
	cRed   = lipgloss.Color("#b24a38")
)

func sty() lipgloss.Style { return lipgloss.NewStyle() }

func style() {
	out, _ = os.Create(os.Args[2] + "/style.txt")
	fgs := func(c color.Color, s string) string { return sty().Foreground(c).Render(s) }
	ascii := lipgloss.Border{Top: "-", Bottom: "-", Left: "|", Right: "|", TopLeft: "+", TopRight: "+", BottomLeft: "+", BottomRight: "+"}
	para := "This person can install apps and manage other accounts, like archinstall's sudo user."
	rec("plain", sty().Render("hello\tworld"))
	rec("fg", fgs(cText, "hello"))
	rec("fg_empty", fgs(cText, ""))
	rec("fg_multiline", fgs(cSub, "one\ntwo words\n"))
	rec("bold", sty().Foreground(cBrand).Bold(true).Render("Yes"))
	rec("faint", sty().Foreground(cGreen).Faint(true).Render("███"))
	rec("bold_faint_bg", sty().Background(cBrand).Foreground(cBg).Bold(true).Faint(true).Render("x"))
	rec("button_on", sty().Padding(0, 3).Background(cBrand).Foreground(cBg).Bold(true).Render("Yes"))
	rec("button_off", sty().Padding(0, 3).Render("No"))
	rec("pad_multi", sty().Padding(1, 2).Render("a\nlonger line"))
	rec("pad_fg", sty().Foreground(cText).Padding(1, 3).Render("ab\nc"))
	rec("width_wrap", sty().Foreground(cSub).Width(30).Render(para))
	rec("width_wrap_narrow", sty().Foreground(cRed).Width(12).Render("⚠ supercalifragilistic expialidocious word-with-dash x"))
	rec("width_wrap_nl", sty().Width(10).Render("ab  cd\n\nefgh ij  "))
	rec("width_pad", sty().Width(20).Padding(0, 2).Render("short words here and there"))
	rec("border_normal", sty().Border(lipgloss.NormalBorder()).BorderForeground(cSub).Padding(1, 3).Render("card\nwider line"))
	rec("border_double_center", sty().Border(lipgloss.DoubleBorder()).BorderForeground(cGreen).Padding(1, 3).Align(lipgloss.Center).Render("Void installed\nok\n"+fgs(cSub, "reboot now")))
	rec("border_ascii", sty().Border(ascii).BorderForeground(cDim).Padding(0, 1).Render("x\nyy"))
	rec("border_nofg", sty().Border(lipgloss.NormalBorder()).Render("é中文"))
	rec("border_styled_inner", sty().Border(lipgloss.NormalBorder()).BorderForeground(cRed).Padding(1, 3).Render(fgs(cText, "a")+" "+sty().Foreground(cBrand).Bold(true).Render("bc")))
	rec("height", sty().Height(4).Render("a\nb"))
	rec("width_height_align", sty().Width(9).Height(3).Align(lipgloss.Right).Render("ab"))
	rec("align_center_odd", sty().Align(lipgloss.Center).Render("a\nbcde\nfg"))
	rec("align_center_width", sty().Width(8).Align(lipgloss.Center).Foreground(cText).Render("abc"))
	blocks := []string{"a\nbb\nccc", fgs(cBrand, "xx") + "\n" + "中", "", "  \nq"}
	for _, p := range []struct {
		n string
		v lipgloss.Position
	}{{"left", lipgloss.Left}, {"center", lipgloss.Center}, {"right", lipgloss.Right}} {
		rec("joinv_"+p.n, lipgloss.JoinVertical(p.v, blocks...))
		rec("joinh_"+p.n, lipgloss.JoinHorizontal(p.v, blocks...))
		rec("joinv1_"+p.n, lipgloss.JoinVertical(p.v, "x"))
		rec("placeh_"+p.n, lipgloss.PlaceHorizontal(11, p.v, "ab\n"+fgs(cSub, "cde")+"\nf"))
		rec("placeh_even_"+p.n, lipgloss.PlaceHorizontal(10, p.v, "abc"))
		rec("placeh_toosmall_"+p.n, lipgloss.PlaceHorizontal(2, p.v, "abc"))
		rec("placev_"+p.n, lipgloss.PlaceVertical(6, p.v, "ab\nc"))
		rec("placev_odd_"+p.n, lipgloss.PlaceVertical(5, p.v, "ab\nc"))
		rec("place_"+p.n, lipgloss.Place(7, 5, p.v, p.v, "ab\nc"))
	}
	rec("joinh_top_pad", lipgloss.JoinHorizontal(lipgloss.Top, "▸ step\n· two", "  ", sty().Border(lipgloss.NormalBorder()).Render("x")))
	for i, s := range widthCases {
		rec(fmt.Sprintf("width_%d", i), fmt.Sprint(lipgloss.Width(s), " ", lipgloss.Height(s)))
	}
	for i, s := range widthCases {
		for _, n := range []int{0, 1, 3, 5, 8} {
			rec(fmt.Sprintf("trunc_%d_%d", i, n), ansi.Truncate(s, n, "…"))
			rec(fmt.Sprintf("truncnt_%d_%d", i, n), ansi.Truncate(s, n, ""))
		}
	}
	for i, s := range wrapCases {
		for _, n := range []int{1, 4, 7, 12, 25} {
			rec(fmt.Sprintf("wrap_%d_%d", i, n), lipgloss.Wrap(s, n, ""))
		}
	}
	out.Close()
}

var widthCases = []string{
	"", "abc", "─┌┐└┘│═╔╗╚╝║", "✓·▸▌❯▏▲●○█░⚠✗", "", "中文字", "é", "éx", "👍", "👍🏽", "👨‍👩‍👧", "⚠️", "🇩🇪",
	"\x1b[38;2;1;2;3mhi\x1b[m there", "a\nlonger\nb", "\x1b[1;38;2;199;93;43mYes\x1b[m 中", "tab\there", "ﬁ", "​z",
}

var wrapCases = []string{
	"This person can install apps and manage other accounts, like archinstall's sudo user.",
	"⚠ supercalifragilistic expialidocious",
	"word-with-dash and   spaces  ",
	"line one\nline two is longer\n\nend",
	"中文字符测试 mixed text",
	"trailing      ",
}

func spring() {
	out, _ = os.Create(os.Args[2] + "/spring.txt")
	fmt.Fprintf(out, "fps30 %.17g\n", harmonica.FPS(30))
	for _, c := range [][2]float64{{3.4, 1.0}, {5.5, 0.85}, {7.0, 0.9}, {6.0, 0.7}, {9.0, 0.8}, {2.0, 1.5}, {0, 0.5}} {
		s := harmonica.NewSpring(harmonica.FPS(30), c[0], c[1])
		pos, vel := 0.0, 0.0
		fmt.Fprintf(out, "spring %g %g", c[0], c[1])
		for i := 0; i < 40; i++ {
			pos, vel = s.Update(pos, vel, 1.0)
			fmt.Fprintf(out, " %.17g,%.17g", pos, vel)
		}
		fmt.Fprintln(out)
	}
	out.Close()
}

func fz() {
	out, _ = os.Create(os.Args[2] + "/fuzzy.txt")
	data := []string{}
	for _, z := range []string{"Africa/Abidjan", "America/New_York", "America/Argentina/Buenos_Aires", "Europe/Berlin", "Europe/London",
		"Europe/Paris", "Asia/Tokyo", "Asia/Kolkata", "Australia/Sydney", "UTC", "Etc/GMT+1", "America/Los_Angeles", "America/Sao_Paulo",
		"Pacific/Auckland", "Europe/Zurich", "en_US.UTF-8", "en_GB.UTF-8", "de_DE.UTF-8", "fr_FR.UTF-8", "es_ES.UTF-8", "pt_BR.UTF-8",
		"us", "uk", "de", "de-latin1", "fr", "fr-latin9", "br-abnt2", "dvorak", "colemak", "es", "it", "jp106", "ru", "se-lat6", "us-acentos",
		"HomeNetwork", "homeNet_5G", "Café Wi-Fi", "ÉCOLE", "Eduroam", "Linksys-2.4", "camelCaseThing", "snake_case_thing"} {
		data = append(data, z)
	}
	for _, q := range []string{"e", "eu", "am", "us", "utf", "de", "ber", "a", "lat", "NY", "ny", "ca", "zz", "é", "É", "home", "cct", "o", "/", "Ame"} {
		fmt.Fprintf(out, "q %s", q)
		for _, m := range fuzzy.Find(q, data) {
			fmt.Fprintf(out, " %d:%d", m.Index, m.Score)
		}
		fmt.Fprintln(out)
	}
	fmt.Fprintln(out, "data", strings.Join(data, "|"))
	out.Close()
}

func colors() {
	out, _ = os.Create(os.Args[2] + "/colors.txt")
	emit := func(r, g, b int) {
		c := color.RGBA{uint8(r), uint8(g), uint8(b), 255}
		fmt.Fprintf(out, "%02x%02x%02x %v %v\n", r, g, b, colorprofile.ANSI256.Convert(c), colorprofile.ANSI.Convert(c))
	}
	for _, h := range []int{0x060607, 0xeae2d5, 0x8c857a, 0x3a3630, 0xc75d2b, 0x88a57d, 0xc79a5b, 0xb24a38, 0xf25623, 0xffd24a} {
		emit(h>>16, h>>8&255, h&255)
	}
	for r := 0; r < 256; r += 51 {
		for g := 0; g < 256; g += 17 {
			for b := 0; b < 256; b += 17 {
				emit(r, g, b)
			}
		}
	}
	out.Close()
}

func main() {
	style()
	spring()
	fz()
	colors()
}
