import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from PIL import Image

from media_probe import ImageInfo, probe_image


def _write_jpeg(path: str, size=(40, 30), make=None, model=None, orientation=None) -> None:
    img = Image.new("RGB", size, color=(10, 20, 30))
    exif = Image.Exif()
    if make is not None:
        exif[0x010F] = make
    if model is not None:
        exif[0x0110] = model
    if orientation is not None:
        exif[0x0112] = orientation
    img.save(path, format="JPEG", exif=exif.tobytes())


class ProbeImageTest(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.mkdtemp()

    def _path(self, name: str) -> str:
        return os.path.join(self._dir, name)

    def test_reads_size_orientation_make_and_model(self):
        p = self._path("a.jpg")
        _write_jpeg(p, size=(40, 30), make="Canon ", model="EOS R5", orientation=6)
        info = probe_image(p)
        self.assertEqual((info.width, info.height), (40, 30))
        self.assertEqual(info.orientation, 6)
        self.assertEqual(info.camera_make, "Canon")
        self.assertEqual(info.camera_model, "EOS R5")

    def test_missing_exif_gives_zero_and_empty(self):
        p = self._path("b.jpg")
        _write_jpeg(p)
        info = probe_image(p)
        self.assertEqual((info.width, info.height), (40, 30))
        self.assertEqual(info.orientation, 0)
        self.assertEqual(info.camera_make, "")
        self.assertEqual(info.camera_model, "")

    def test_undecodable_file_gives_defaults_and_does_not_raise(self):
        p = self._path("c.jpg")
        with open(p, "wb") as f:
            f.write(b"not an image")
        self.assertEqual(probe_image(p), ImageInfo())

    def test_missing_file_gives_defaults_and_does_not_raise(self):
        self.assertEqual(probe_image(self._path("nope.jpg")), ImageInfo())


if __name__ == "__main__":
    unittest.main()
