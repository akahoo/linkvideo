package cn.lokmir.doucun;

import java.io.*;
import java.net.*;
import java.nio.file.Files;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk=34)
public class RangeTest {
    static class Fake extends Transfer {
        int code=200;String tag="\"v1\"";
        byte[] bytes={1,2};
        HttpURLConnection open(URL url){
            return new HttpURLConnection(url){
                public void connect(){}
                public void disconnect(){}
                public boolean usingProxy(){return false;}
                public int getResponseCode(){
                    if(code==206){
                        assertEquals("bytes=2-",getRequestProperty("Range"));
                        assertEquals("\"v1\"",getRequestProperty("If-Range"));
                    }
                    return code;
                }
                public long getContentLengthLong(){return code==206?2:4;}
                public String getHeaderField(String name){
                    if("ETag".equals(name))return tag;
                    return "Content-Range".equals(name)?"bytes 2-3/4":null;
                }
                public InputStream getInputStream(){return new ByteArrayInputStream(bytes);}
            };
        }
    }
    @Test public void resumeOrRestartWithoutMixingBytes()throws Exception{
        String url="https://v3.douyinvod.com/hash/video/clip/";
        Transfer.referer="https://www.douyin.com/";Transfer.agent="test";Transfer.stop=false;
        for(int mode=0;mode<3;mode++){
            Fake f=new Fake();f.sample=android.os.SystemClock.elapsedRealtime();
            File tmp=File.createTempFile("movie",".part");
            PartialVideo v=new PartialVideo();
            try{f.download(url,tmp,true,false,v);fail();}catch(IOException expected){}
            assertEquals(2,tmp.length());
            f.code=mode==1?200:206;
            f.bytes=mode==1?new byte[]{1,2,3,4}:new byte[]{3,4};
            if(mode==2){
                f.tag="\"v2\"";
                try{f.download(url,tmp,true,false,v);fail();}catch(IOException expected){}
                assertNull(v.validator(2));assertEquals(2,tmp.length());
                f.code=200;f.bytes=new byte[]{1,2,3,4};
            }
            f.download(url,tmp,true,false,v);
            assertArrayEquals(new byte[]{1,2,3,4},Files.readAllBytes(tmp.toPath()));
            assertTrue(Transfer.connections.isEmpty());assertTrue(tmp.delete());
        }
    }
}
