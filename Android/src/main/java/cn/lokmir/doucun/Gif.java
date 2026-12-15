package cn.lokmir.doucun;

import java.io.*;
import java.util.*;

final class Gif {
    final OutputStream out;
    Gif(OutputStream stream,int w,int h,int loops)throws IOException{
        out=stream;
        out.write("GIF89a".getBytes("US-ASCII"));
        word(w);word(h);out.write(247);word(0);
        for(int i=0;i<256;i++){
            out.write((i>>5)*255/7);out.write(((i>>2)&7)*255/7);out.write((i&3)*85);
        }
        if(loops!=1){
            out.write(new byte[]{33,-1,11});out.write("NETSCAPE2.0".getBytes("US-ASCII"));
            out.write(3);out.write(1);word(Math.max(0,loops-1));out.write(0);
        }
    }
    void word(int n)throws IOException{out.write(n);out.write(n>>8);}
    void frame(int[] pixels,int w,int h,int ms)throws IOException{
        out.write(new byte[]{33,-7,4,4});word(Math.max(2,Math.min(65535,(ms+5)/10)));word(0);
        out.write(44);word(0);word(0);word(w);word(h);out.write(0);out.write(8);
        // Clear before a 10-bit code would be needed. Keep a small frame-local dictionary.
        int[] keys=new int[1024],codes=new int[1024];
        int prefix=-1,next=258;
        code(256);
        for(int rgb:pixels){
            int c=((rgb>>16)&224)|((rgb>>11)&28)|((rgb>>6)&3);
            if(prefix<0){prefix=c;continue;}
            int key=1+(prefix<<8)+c;
            int n=(key*0x9e3779b9)>>>22;
            while(keys[n]!=0&&keys[n]!=key)n=(n+1)&1023;
            if(keys[n]==key){prefix=codes[n];continue;}
            code(prefix);
            if(next>=510){code(256);Arrays.fill(keys,0);next=258;}
            else{keys[n]=key;codes[n]=next++;}
            prefix=c;
        }
        code(prefix);code(257);
        if(bits>0)put(buffer&255);
        bits=buffer=0;flush();out.write(0);
    }
    byte[] block=new byte[255];
    int bits,buffer,count;
    void put(int b)throws IOException{block[count++]=(byte)b;if(count==255)flush();}
    void flush()throws IOException{if(count>0){out.write(count);out.write(block,0,count);count=0;}}
    void code(int c)throws IOException{
        buffer|=c<<bits;bits+=9;
        while(bits>=8){put(buffer&255);buffer>>>=8;bits-=8;}
    }
    void finish()throws IOException{out.write(59);}
}
