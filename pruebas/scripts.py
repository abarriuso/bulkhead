#!/usr/bin/env python3
"""Prueba scripts/secretos y scripts/actividad con carpetas de verdad: python3 pruebas/scripts.py"""
import contextlib
import importlib.machinery
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.dont_write_bytecode = True


def cargar(nombre):
    cargador = importlib.machinery.SourceFileLoader(nombre, str(SCRIPTS / nombre))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


actividad = cargar("actividad")


class Carpeta(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.raiz = self.base / "proyecto"
        self.raiz.mkdir()

    def escribir(self, ruta, texto="x"):
        p = self.raiz / ruta
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(texto if isinstance(texto, bytes) else texto.encode())
        return p


class Secretos(Carpeta):
    def buscar(self, **entorno):
        r = subprocess.run([sys.executable, str(SCRIPTS / "secretos"), str(self.raiz)],
                           capture_output=True, text=True, env={**os.environ, **entorno})
        return r.returncode, dict(reversed(l.split("|")) for l in r.stdout.splitlines())

    def test_encuentra_por_nombre_y_por_contenido(self):
        self.escribir("a/.env", "CLAVE=1")
        self.escribir("notas.txt", "token ghp_" + "a" * 36)
        self.escribir("config.py", "url = 'postgres://ana:secreta1@db/x'")
        codigo, avisos = self.buscar()
        self.assertEqual(codigo, 0)
        self.assertEqual(set(avisos), {"a/.env", "notas.txt", "config.py"})
        self.assertIn("GitHub", avisos["notas.txt"])

    def test_no_avisa_de_lo_que_se_puede_compartir(self):
        self.escribir(".env.example", "CLAVE=")
        self.escribir("publica.pem", "-----BEGIN PUBLIC KEY-----\nabc")
        self.escribir("node_modules/x/.env", "CLAVE=1")
        self.escribir("codigo.py", "print('hola')")
        self.assertEqual(self.buscar(), (0, {}))

    def test_un_pem_con_la_parte_privada_si_es_un_secreto(self):
        self.escribir("par.pem", "-----BEGIN CERTIFICATE-----\nabc\n-----BEGIN RSA PRIVATE KEY-----\nabc")
        self.assertIn("par.pem", self.buscar()[1])

    def test_un_ejemplo_con_una_clave_de_verdad_tambien(self):
        self.escribir(".env.example", "AWS=AKIA" + "A" * 16)
        self.assertIn("AWS", self.buscar()[1][".env.example"])

    def test_el_nombre_de_un_archivo_no_mueve_la_terminal(self):
        self.escribir("a\x1b[2J|b.key")
        self.assertEqual(list(self.buscar()[1]), ["a?[2J¦b.key"])

    def test_avisa_si_no_le_da_tiempo_a_terminar(self):
        self.escribir("a.txt")
        self.assertEqual(self.buscar(SECRETOS_SEGUNDOS="-1")[0], 3)


class Actividad(Carpeta):
    def setUp(self):
        super().setUp()
        self.copias = self.base / "copias"
        self.copias.mkdir()
        for nombre, valor in (("RAIZ", str(self.raiz)), ("COPIAS", str(self.copias)),
                              ("REGISTRO", str(self.base / "conexiones.log")), ("como_node", self.en_un_hijo)):
            cambio = mock.patch.object(actividad, nombre, valor)
            cambio.start()
            self.addCleanup(cambio.stop)

    @staticmethod
    def en_un_hijo(funcion):
        """Como como_node, pero sin cambiar de usuario: aquí no hay ningún «node»."""
        datos = io.BytesIO()
        funcion(datos)
        return os.spawnlp(os.P_NOWAIT, "true", "true"), io.BytesIO(datos.getvalue())

    def copiar(self):
        # Las mismas opciones que usa scripts/copias.
        subprocess.run(["tar", "-C", self.raiz, "--exclude=./node_modules", "-czf",
                        self.copias / "2026-01-02_030405_sesion.tar.gz", "."], check=True)

    def decir(self, funcion):
        with contextlib.redirect_stdout(io.StringIO()) as salida:
            funcion()
        return salida.getvalue()

    def test_sin_cambios_aunque_haya_enlaces_duros(self):
        os.link(self.escribir("a.txt", "hola"), self.raiz / "b.txt")
        self.escribir("con\nsalto.txt")
        self.copiar()
        self.assertIn("Sin cambios", self.decir(actividad.cambios))

    def test_distingue_nuevos_modificados_y_borrados(self):
        self.escribir("cambia.txt", "1")
        self.escribir("sobra.txt")
        self.escribir("igual.txt")
        self.copiar()
        self.escribir("cambia.txt", "12")
        (self.raiz / "sobra.txt").unlink()
        self.escribir("nuevo.txt")
        self.escribir(".git/index")
        self.escribir("node_modules/x.js")
        lineas = [l.strip() for l in self.decir(actividad.cambios).splitlines()[1:]]
        self.assertEqual(lineas, ["Nuevos: 1", "nuevo.txt", "Modificados: 1", "cambia.txt", "Borrados: 1", "sobra.txt"])

    def test_una_copia_danada_no_es_un_fallo_del_programa(self):
        (self.copias / "2026-01-02_030405_sesion.tar.gz").write_bytes(b"nada")
        self.assertIn("dañada", self.decir(actividad.cambios))

    def test_la_hora_de_la_copia_es_la_del_usuario(self):
        self.escribir("a.txt")
        self.copiar()
        with mock.patch.dict(os.environ, TZ="Europe/Madrid"):
            time.tzset()
            self.addCleanup(time.tzset)
            self.assertIn("02/01/2026 a las 04:04", self.decir(actividad.cambios))

    def test_cuenta_las_conexiones_por_como_acabaron(self):
        Path(actividad.REGISTRO).write_text(
            "1 TCP_TUNNEL/200 CONNECT api.anthropic.com:443 host=a sni=a\n" * 2
            + "1 TCP_DENIED/403 CONNECT malo.example:443 host=a sni=-\n"
            + "1 TCP_DENIED/403 CONNECT example.com:443 host=a sni=-\n"
            + "1 TCP_DENIED/403 GET http://\x1b[31m/x host=a sni=-\n")
        dicho = self.decir(actividad.conexiones)
        self.assertIn("api.anthropic.com  (2)", dicho)
        self.assertIn("malo.example  (1)", dicho)
        self.assertNotIn(" example.com", dicho)
        self.assertNotIn("\x1b", dicho)

    def test_el_zip_no_lleva_git_ni_nombres_que_en_windows_son_rutas(self):
        self.escribir("src/a.py", "hola")
        self.escribir("instalar.ps1")
        self.escribir("..\\fuera.txt")
        self.escribir("C:algo.txt")
        self.escribir(".git/config")
        dicho = self.decir(lambda: self.assertEqual(actividad.exportar(), 0))
        with zipfile.ZipFile(self.copias / ".exportar.zip") as z:
            self.assertEqual(sorted(z.namelist()), ["instalar.ps1", "src/a.py"])
            self.assertEqual(z.read("src/a.py"), b"hola")
        self.assertIn("Ejecutables, revísalos antes de abrirlos: 1", dicho)


if __name__ == "__main__":
    unittest.main()
