package cn.lokmir.doucun;

import org.junit.Test;
import static org.junit.Assert.*;

public class DroitongTest {
    @Test public void explicitMarkersOnly(){
        assertTrue(Droitong.matches("com.zhuoyi.appstore.lite","",""));
        assertTrue(Droitong.matches(null,"vendor/DroiTong-user",""));
        assertTrue(Droitong.matches(null,"","1:cpu:/zhuoyi/session"));
        assertTrue(Droitong.matches(null,"","0::/ZhuoYiTong-123"));
        assertFalse(Droitong.matches(null,"",""));
        assertFalse(Droitong.bundledStore(false,false));
        assertTrue(Droitong.bundledStore(false,true));
        assertTrue(Droitong.bundledStore(true,false));
        assertFalse(Droitong.matches("com.android.vending","Android Huawei TGR-W10 HarmonyOS","0::/uid_10200"));
        assertFalse(Droitong.matches("com.zhuoyi.appstore.lite.fake","android ZYT","1:cpu:/isulad/lxc/anco"));
        assertFalse(Droitong.matches(null,"notdroitong","/zhuoyifake"));
    }
    @Test public void menuHasTwoChoicesAndDisclosesExport(){
        assertArrayEquals(new String[]{"分享原文件","分享到微信"},Droitong.menu(false));
        assertEquals(2,Droitong.menu(true).length);
        for(String item:Droitong.menu(true))assertTrue(item.contains("先存相册"));
    }
}
